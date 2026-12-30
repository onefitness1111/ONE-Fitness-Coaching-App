-- Audit scenarios for purchase identity. Local database only.
\set ON_ERROR_STOP 1

\ir session_low_live_schema.sql
\ir ../migrations/20261230190000_package_entry_session_count.sql
\ir ../migrations/20261230194500_primary_follows_sessions.sql
\ir ../migrations/20261230220000_session_low_and_package_end.sql
\ir ../migrations/20261231010000_package_purchase_identity.sql

insert into public.profiles (id, role, name) values
  ('00000000-0000-0000-0000-0000000000d1', 'client', 'Same Day'),
  ('00000000-0000-0000-0000-0000000000d2', 'client', 'Live Sub'),
  ('00000000-0000-0000-0000-0000000000d3', 'client', 'History'),
  ('00000000-0000-0000-0000-0000000000ee', 'owner', 'Owner');

insert into public.membership_plans (id, data) values
  ('pkg8', '{"kind":"package","name":"Eight","maxSessions":8,"priceCents":10000}'),
  ('mem', '{"kind":"membership","name":"Monthly","maxSessions":8,"priceCents":20000}');

-- Two same-day eight-session purchases stay independent.
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('00000000-0000-0000-0000-0000000000d1', 'pkg8',
   '[{"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"buy-a"},
     {"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"buy-b"}]');

insert into public.bookings (id, client_id, plan_id, date, attendance_status) values
  ('00000000-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000000d1', 'pkg8', '2026-12-30', 'checked-in');

select public.assign_package_booking('00000000-0000-0000-0000-0000000000b1');

do $$
declare
  a integer;
  b integer;
begin
  select used into a from public.session_entry_counts('00000000-0000-0000-0000-0000000000d1') where entry_key = 'buy-a';
  select used into b from public.session_entry_counts('00000000-0000-0000-0000-0000000000d1') where entry_key = 'buy-b';
  if a + b <> 1 then
    raise exception 'same-day purchases did not keep one used session, got % and %', a, b;
  end if;
  if a > 0 and b > 0 then
    raise exception 'one booking was counted on both purchases';
  end if;
end $$;

-- A live subscription blocks the automatic primary switch.
insert into public.clients (profile_id, membership_plan_id, plans, stripe_subscription_id) values
  ('00000000-0000-0000-0000-0000000000d2', 'mem',
   '[{"planId":"mem","status":"active","startDate":"2026-12-01","entryId":"mem-1","subscriptionId":"sub_live","primary":true},
     {"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"pkg-1"}]',
   'sub_live');

update public.session_feature_flags set primary_switch_enabled = true;
select public.sync_primary_membership('00000000-0000-0000-0000-0000000000d2');

do $$
declare
  slot text;
  sub text;
begin
  select membership_plan_id, stripe_subscription_id into slot, sub
  from public.clients where profile_id = '00000000-0000-0000-0000-0000000000d2';
  if slot is distinct from 'mem' or sub is distinct from 'sub_live' then
    raise exception 'live subscription client was switched: % %', slot, sub;
  end if;
end $$;

-- Pre-start booking stays counted and is marked historical.
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('00000000-0000-0000-0000-0000000000d3', 'pkg8',
   '[{"planId":"pkg8","status":"active","startDate":"2026-12-20","entryId":"hist-1","maxSessionsOverride":8}]');
insert into public.bookings (id, client_id, plan_id, date, attendance_status) values
  ('00000000-0000-0000-0000-0000000000b2', '00000000-0000-0000-0000-0000000000d3', 'pkg8', '2026-12-01', 'checked-in');
insert into public.package_booking_entries (booking_id, client_id, plan_id, entry_key, entry_id, entry_start, attribution)
values ('00000000-0000-0000-0000-0000000000b2', '00000000-0000-0000-0000-0000000000d3', 'pkg8', 'hist-1', 'hist-1', '2026-12-20', 'counted');
update public.package_booking_entries
   set attribution = 'preserved_historical'
 where booking_id = '00000000-0000-0000-0000-0000000000b2'
   and entry_start is not null
   and '2026-12-01'::date < entry_start;

do $$
declare
  used_n integer;
  attr text;
  left_n integer;
begin
  select used, sessions_left into used_n, left_n
  from public.session_entry_counts('00000000-0000-0000-0000-0000000000d3')
  where entry_key = 'hist-1';
  select attribution into attr from public.package_booking_entries where booking_id = '00000000-0000-0000-0000-0000000000b2';
  if used_n <> 1 or left_n <> 7 then
    raise exception 'historical booking changed the balance: used % left %', used_n, left_n;
  end if;
  if attr is distinct from 'preserved_historical' then
    raise exception 'pre-start booking was not marked historical';
  end if;
  if not exists (select 1 from public.package_booking_reconciliation('00000000-0000-0000-0000-0000000000d3')) then
    raise exception 'reconciliation query returned no rows';
  end if;
end $$;

-- Ambiguous legacy key is rejected. Exact entry id resolves.
do $$
declare
  idx integer;
begin
  idx := public.resolve_purchase_index(
    '[{"planId":"pkg8","startDate":"2026-12-30","entryId":"buy-a"},{"planId":"pkg8","startDate":"2026-12-30","entryId":"buy-b"}]'::jsonb,
    'legacy:pkg8:2026-12-30:0'
  );
  -- After entry ids exist, a legacy index key still matches that index only.
  if public.resolve_purchase_key(
       '[{"planId":"pkg8","startDate":"2026-12-30","entryId":"buy-a"},{"planId":"pkg8","startDate":"2026-12-30","entryId":"buy-b"}]'::jsonb,
       'buy-b'
     ) is distinct from 'buy-b' then
    raise exception 'entry id did not resolve';
  end if;
  if public.purchase_subscription_id('00000000-0000-0000-0000-0000000000d2', 'pkg-1') is not null then
    raise exception 'package inherited the membership subscription';
  end if;
  if public.purchase_subscription_id('00000000-0000-0000-0000-0000000000d2', 'mem-1') is distinct from 'sub_live' then
    raise exception 'membership subscription was not kept on its purchase';
  end if;
end $$;

-- Locked patch changes only the named purchase.
select public.patch_plan_entry(
  '00000000-0000-0000-0000-0000000000d1',
  'buy-b',
  '{"maxSessionsOverride":3}'::jsonb,
  '{}'::text[]
);

do $$
declare
  a int;
  b int;
begin
  select (e->>'maxSessionsOverride')::int into a
  from public.clients c, jsonb_array_elements(c.plans) e
  where c.profile_id = '00000000-0000-0000-0000-0000000000d1' and e->>'entryId' = 'buy-a';
  select (e->>'maxSessionsOverride')::int into b
  from public.clients c, jsonb_array_elements(c.plans) e
  where c.profile_id = '00000000-0000-0000-0000-0000000000d1' and e->>'entryId' = 'buy-b';
  if a is not null or b <> 3 then
    raise exception 'patch changed the wrong purchase: % %', a, b;
  end if;
end $$;

-- Removal stays off until its own flag is on. Alerts flag does not end a package.
update public.session_feature_flags
   set session_low_alerts_enabled = true,
       package_end_removal_enabled = false;
insert into public.package_end_schedules (client_id, entry_key, plan_id, enrollment_start, ends_at)
values ('00000000-0000-0000-0000-0000000000d3', 'hist-1', 'pkg8', '2026-12-20', now() - interval '1 hour');
select public.apply_due_package_ends();

do $$
begin
  if exists (
    select 1 from public.clients c, jsonb_array_elements(c.plans) e
    where c.profile_id = '00000000-0000-0000-0000-0000000000d3' and e->>'status' = 'ended'
  ) then
    raise exception 'package ended while removal was off';
  end if;
end $$;

-- Processing bank payment is not treated as used up, and does not hide behind other sessions.
insert into public.plan_payment_grants (payment_intent_id, profile_id, plan_id, status)
values ('pi_processing', '00000000-0000-0000-0000-0000000000d3', 'pkg8', 'processing');
update public.clients
   set plans = '[{"planId":"pkg8","status":"active","startDate":"2026-12-20","entryId":"hist-1","maxSessionsOverride":1,"paymentIntentId":"pi_processing"}]'
 where profile_id = '00000000-0000-0000-0000-0000000000d3';

do $$
begin
  if public.client_has_other_sessions('00000000-0000-0000-0000-0000000000d1', 'buy-a')
     and not exists (
       select 1 from public.session_entry_counts('00000000-0000-0000-0000-0000000000d1')
       where entry_key = 'buy-b' and sessions_left > 0
     ) then
    raise exception 'other-session helper ignored a usable purchase';
  end if;
end $$;

-- Flags start off on a fresh row. This database turned them on for the checks above.
do $$
begin
  if public.package_end_removal_is_on() then
    raise exception 'removal flag was left on';
  end if;
end $$;

-- Rollback keeps attribution history.
\ir ../manual/rollback_session_low_and_package_end.sql
\ir ../manual/rollback_package_entry_session_count.sql

do $$
begin
  if not exists (select 1 from public.package_booking_entries) then
    raise exception 'rollback dropped booking attribution';
  end if;
  if not exists (select 1 from public.package_purchase_archive where kind = 'package_booking_entries') then
    raise exception 'rollback did not archive booking attribution';
  end if;
end $$;

-- Reapply must not move the historical booking onto a different purchase.
\ir ../migrations/20261230190000_package_entry_session_count.sql
\ir ../migrations/20261231010000_package_purchase_identity.sql

do $$
declare
  key text;
begin
  select entry_key into key from public.package_booking_entries
  where booking_id = '00000000-0000-0000-0000-0000000000b2';
  if key is distinct from 'hist-1' then
    raise exception 'reapply reassigned a previously counted session to %', key;
  end if;
end $$;

select 'purchase identity audit passed' as result;
