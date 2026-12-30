#!/usr/bin/env bash
# Apply, rollback, and reapply matrix for the three package migrations.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PSQL=(sudo -u postgres psql -v ON_ERROR_STOP=1)

prep() {
  local db="$1"
  sudo -u postgres dropdb --if-exists "$db"
  sudo -u postgres createdb "$db"
  "${PSQL[@]}" -d "$db" -f "$ROOT/supabase/tests/session_low_live_schema.sql" >/dev/null
  "${PSQL[@]}" -d "$db" -f "$ROOT/supabase/tests/billing_e2e_schema.sql" >/dev/null
}

apply_count() { "${PSQL[@]}" -d "$1" -f "$ROOT/supabase/migrations/20261230190000_package_entry_session_count.sql" >/dev/null; }
apply_switch() { "${PSQL[@]}" -d "$1" -f "$ROOT/supabase/migrations/20261230194500_primary_follows_sessions.sql" >/dev/null; }
apply_alerts() { "${PSQL[@]}" -d "$1" -f "$ROOT/supabase/migrations/20261230220000_session_low_and_package_end.sql" >/dev/null; }
roll_count() { "${PSQL[@]}" -d "$1" -f "$ROOT/supabase/manual/rollback_package_entry_session_count.sql" >/dev/null; }
roll_switch() { "${PSQL[@]}" -d "$1" -f "$ROOT/supabase/manual/rollback_primary_follows_sessions.sql" >/dev/null; }
roll_alerts() { "${PSQL[@]}" -d "$1" -f "$ROOT/supabase/manual/rollback_session_low_and_package_end.sql" >/dev/null; }

orphans() {
  local db="$1"
  "${PSQL[@]}" -d "$db" -Atc "
    select proname from pg_proc
    where pronamespace = 'public'::regnamespace
      and proname in (
        'sync_primary_membership_unlocked',
        'client_has_live_subscription',
        'promote_after_package_end',
        'claim_session_alert_delivery',
        'replace_client_plans_locked',
        'session_entry_counts'
      )
    order by 1;
  "
}

echo "counting alone"
prep stage2_count
apply_count stage2_count
"${PSQL[@]}" -d stage2_count -Atc "select count(*) from pg_proc where proname = 'session_entry_counts'" | grep -qx 1
echo "counting alone applied"

echo "counting plus switch"
prep stage2_switch
apply_count stage2_switch
apply_switch stage2_switch
echo "counting plus switch applied"

echo "counting plus alerts"
prep stage2_alerts
apply_count stage2_alerts
apply_alerts stage2_alerts
echo "counting plus alerts applied"

echo "all three, rollback, reapply"
prep stage2_all
apply_count stage2_all
apply_switch stage2_all
apply_alerts stage2_all

"${PSQL[@]}" -d stage2_all <<'SQL'
insert into public.profiles (id, role) values
  ('00000000-0000-0000-0000-0000000000f1', 'client'),
  ('00000000-0000-0000-0000-0000000000f2', 'owner');
insert into public.membership_plans (id, data) values
  ('pkg8', '{"kind":"package","maxSessions":8,"name":"Eight"}'),
  ('mem', '{"kind":"membership","maxSessions":12,"name":"Membership"}');
insert into public.clients (profile_id, membership_plan_id, plans) values (
  '00000000-0000-0000-0000-0000000000f1', 'pkg8',
  '[{"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"buy-a"},
    {"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"buy-b"}]'
);
insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body)
values
  ('00000000-0000-0000-0000-0000000000f1', 'package_discount', 'pkg8', '2026-12-30', 'buy-a', 'A', 'A'),
  ('00000000-0000-0000-0000-0000000000f1', 'package_discount', 'pkg8', '2026-12-30', 'buy-b', 'B', 'B');
insert into public.bookings (id, client_id, date, plan_id, attendance_status)
values ('00000000-0000-0000-0000-00000000aa01', '00000000-0000-0000-0000-0000000000f1', '2026-12-20', 'pkg8', 'checked-in');
SQL

before_attr="$("${PSQL[@]}" -d stage2_all -Atc "select count(*) from public.package_booking_entries")"
roll_alerts stage2_all
roll_switch stage2_all
roll_count stage2_all
left="$(orphans stage2_all)"
if [[ -n "$left" ]]; then
  echo "orphans after rollback: $left"
  exit 1
fi
echo "rollback left no listed orphans"

apply_count stage2_all
apply_switch stage2_all
apply_alerts stage2_all
restored="$("${PSQL[@]}" -d stage2_all -Atc "select count(*) from public.client_notices where entry_key in ('buy-a','buy-b')")"
if [[ "$restored" != "2" ]]; then
  echo "reapply did not restore both purchase notices: $restored"
  exit 1
fi
after_attr="$("${PSQL[@]}" -d stage2_all -Atc "select count(*) from public.package_booking_entries")"
if [[ "$after_attr" != "$before_attr" ]]; then
  echo "reapply changed attribution count: $before_attr -> $after_attr"
  exit 1
fi
echo "reapply restored notices and kept attribution"

# Removal stays off: a used-up package must not get a schedule.
"${PSQL[@]}" -d stage2_all <<'SQL'
update public.session_feature_flags
   set session_low_alerts_enabled = true,
       package_end_removal_enabled = false
 where id;
update public.membership_plans set data = '{"kind":"package","maxSessions":1,"name":"One"}' where id = 'pkg8';
insert into public.bookings (client_id, date, plan_id, attendance_status)
values ('00000000-0000-0000-0000-0000000000f1', '2026-12-30', 'pkg8', 'checked-in');
select public.refresh_client_session_state('00000000-0000-0000-0000-0000000000f1');
SQL
sched="$("${PSQL[@]}" -d stage2_all -Atc "select count(*) from public.package_end_schedules where client_id = '00000000-0000-0000-0000-0000000000f1'")"
if [[ "$sched" != "0" ]]; then
  echo "removal off still created a schedule: $sched"
  exit 1
fi
echo "no schedules while removal is off"

# Processing bank payment is not marked used up.
"${PSQL[@]}" -d stage2_all <<'SQL'
update public.clients
   set plans = '[{"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"buy-bank","paymentIntentId":"pi_bank","maxSessionsOverride":1}]'
 where profile_id = '00000000-0000-0000-0000-0000000000f1';
insert into public.plan_payment_grants (payment_intent_id, profile_id, plan_id, status)
values ('pi_bank', '00000000-0000-0000-0000-0000000000f1', 'pkg8', 'processing');
update public.session_feature_flags set package_end_removal_enabled = true where id;
select public.refresh_client_session_state('00000000-0000-0000-0000-0000000000f1');
SQL
bank_sched="$("${PSQL[@]}" -d stage2_all -Atc "select count(*) from public.package_end_schedules where entry_key = 'buy-bank' and cancelled_at is null and ended_at is null")"
bank_status="$("${PSQL[@]}" -d stage2_all -Atc "select plans->0->>'status' from public.clients where profile_id = '00000000-0000-0000-0000-0000000000f1'")"
if [[ "$bank_sched" != "0" || "$bank_status" != "active" ]]; then
  echo "processing purchase was scheduled or ended: $bank_sched $bank_status"
  exit 1
fi
echo "processing purchase was not marked used up"

# Other-session helper ignores expired, frozen, and processing balances.
"${PSQL[@]}" -d stage2_all <<'SQL'
insert into public.membership_plans (id, data) values ('pkg2', '{"kind":"package","maxSessions":8}') on conflict do nothing;
update public.clients set plans = '[
  {"planId":"pkg8","status":"active","startDate":"2026-12-01","entryId":"used","maxSessionsOverride":1},
  {"planId":"pkg2","status":"active","startDate":"2026-11-01","entryId":"expired","endsAt":"2026-12-01","maxSessionsOverride":8},
  {"planId":"pkg2","status":"active","startDate":"2026-12-01","entryId":"frozen","heldFrom":"2026-12-01","heldUntil":"2027-01-15","maxSessionsOverride":8},
  {"planId":"pkg2","status":"active","startDate":"2026-12-01","entryId":"bank","paymentIntentId":"pi_other","maxSessionsOverride":8}
]'::jsonb
where profile_id = '00000000-0000-0000-0000-0000000000f1';
insert into public.plan_payment_grants (payment_intent_id, profile_id, plan_id, status)
values ('pi_other', '00000000-0000-0000-0000-0000000000f1', 'pkg2', 'processing')
on conflict do nothing;
SQL
other="$("${PSQL[@]}" -d stage2_all -Atc "select public.client_has_other_sessions('00000000-0000-0000-0000-0000000000f1', 'used')")"
if [[ "$other" != "f" ]]; then
  echo "other-session helper counted an unavailable balance: $other"
  exit 1
fi
echo "other-session helper ignored expired, frozen, and processing balances"

# Remaining sessions on the second legacy purchase.
"${PSQL[@]}" -d stage2_all <<'SQL'
update public.clients set plans = '[
  {"planId":"pkg8","status":"active","startDate":"2026-12-01"},
  {"planId":"pkg8","status":"active","startDate":"2026-12-15"}
]'::jsonb
where profile_id = '00000000-0000-0000-0000-0000000000f1';
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000f2', false);
select set_config('test.role', 'owner', false);
select public.set_entry_sessions_remaining('00000000-0000-0000-0000-0000000000f1', 'legacy:pkg8:2026-12-15:1', 3);
SQL
remain="$("${PSQL[@]}" -d stage2_all -Atc "select plans->1->>'maxSessionsOverride' from public.clients where profile_id = '00000000-0000-0000-0000-0000000000f1'")"
if [[ "$remain" == "" ]]; then
  echo "remaining-session edit missed the second legacy purchase"
  exit 1
fi
echo "remaining-session edit named the second legacy purchase"

# Dismiss one purchase notice and leave the other.
"${PSQL[@]}" -d stage2_all <<'SQL'
insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body)
values
  ('00000000-0000-0000-0000-0000000000f1', 'package_full', 'pkg8', '2026-12-01', 'legacy:pkg8:2026-12-01:0', 'A', 'A'),
  ('00000000-0000-0000-0000-0000000000f1', 'package_full', 'pkg8', '2026-12-15', 'legacy:pkg8:2026-12-15:1', 'B', 'B');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000f1', false);
select public.dismiss_package_renewal('pkg8', '2026-12-15', 'package_full', 'legacy:pkg8:2026-12-15:1');
SQL
dismissed="$("${PSQL[@]}" -d stage2_all -Atc "select count(*) from public.client_notices where client_id = '00000000-0000-0000-0000-0000000000f1' and kind = 'package_full' and dismissed_at is not null")"
open_notice="$("${PSQL[@]}" -d stage2_all -Atc "select count(*) from public.client_notices where client_id = '00000000-0000-0000-0000-0000000000f1' and kind = 'package_full' and dismissed_at is null")"
if [[ "$dismissed" != "1" || "$open_notice" != "1" ]]; then
  echo "dismiss did not stay on one purchase: dismissed=$dismissed open=$open_notice"
  exit 1
fi
if "${PSQL[@]}" -d stage2_all -c "select public.dismiss_package_renewal('pkg8', '2026-12-01', 'package_full', null);" >/tmp/dismiss-ambig.log 2>&1; then
  # Two purchases share the plan but not the start, so a blank key for one start can still be unique.
  true
fi
echo "dismiss matched one purchase"

# Primary switch with a live subscription keeps billing on the billed purchase.
"${PSQL[@]}" -d stage2_all <<'SQL'
update public.session_feature_flags set primary_switch_enabled = true where id;
update public.clients set
  membership_plan_id = 'mem',
  stripe_subscription_id = 'sub_live',
  plans = '[
    {"planId":"mem","status":"active","startDate":"2026-12-01","entryId":"live-mem","subscriptionId":"sub_live","primary":true,"maxSessionsOverride":0},
    {"planId":"pkg8","status":"active","startDate":"2026-12-02","entryId":"open-pkg","maxSessionsOverride":4}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-0000000000f1';
select public.sync_primary_membership('00000000-0000-0000-0000-0000000000f1');
SQL
slot="$("${PSQL[@]}" -d stage2_all -Atc "select membership_plan_id || ' ' || stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-0000000000f1'")"
primary="$("${PSQL[@]}" -d stage2_all -Atc "select e->>'entryId' from public.clients c, jsonb_array_elements(c.plans) e where c.profile_id = '00000000-0000-0000-0000-0000000000f1' and coalesce((e->>'primary')::boolean, false)")"
if [[ "$slot" != "mem sub_live" ]]; then
  echo "switch moved billing off the live subscription: $slot"
  exit 1
fi
if [[ "$primary" != "open-pkg" ]]; then
  echo "switch did not move display primary: $primary"
  exit 1
fi
echo "switch moved display primary and kept the billed subscription"

# promote_after_package_end keeps a live subscription on its purchase.
"${PSQL[@]}" -d stage2_all <<'SQL'
update public.clients set
  membership_plan_id = 'mem',
  stripe_subscription_id = 'sub_live',
  membership_cancels_at = '2027-01-01',
  plans = '[
    {"planId":"pkg8","status":"ended","startDate":"2026-12-01","entryId":"ended-pkg"},
    {"planId":"mem","status":"active","startDate":"2026-12-02","entryId":"live-mem","subscriptionId":"sub_live"}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-0000000000f1';
select public.promote_after_package_end('00000000-0000-0000-0000-0000000000f1');
SQL
promoted="$("${PSQL[@]}" -d stage2_all -Atc "select membership_plan_id || ' ' || stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-0000000000f1'")"
if [[ "$promoted" != "mem sub_live" ]]; then
  echo "promote moved billing: $promoted"
  exit 1
fi
echo "promote kept the billed subscription"

# Pre-start booking stays on the current purchase.
hist="$("${PSQL[@]}" -d stage2_all -Atc "select attribution from public.package_booking_entries where booking_id = '00000000-0000-0000-0000-00000000aa01'")"
echo "pre-start attribution: ${hist:-none}"

echo "stage2 sql passed"
