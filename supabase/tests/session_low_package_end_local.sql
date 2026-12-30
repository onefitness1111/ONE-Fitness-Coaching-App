-- Local check for 20261230220000_session_low_and_package_end.sql.
-- Never run against the live project.
\set ON_ERROR_STOP 1

\ir session_low_live_schema.sql
\ir ../migrations/20261230190000_package_entry_session_count.sql
\ir ../migrations/20261230190000_package_entry_session_count.sql
\ir ../migrations/20261230194500_primary_follows_sessions.sql
\ir ../migrations/20261230220000_session_low_and_package_end.sql
\ir ../migrations/20261230220000_session_low_and_package_end.sql
\ir ../migrations/20261231010000_package_purchase_identity.sql
update public.session_feature_flags
   set primary_switch_enabled = true,
       session_low_alerts_enabled = true,
       package_end_removal_enabled = true;

insert into public.profiles (id, role, name) values
  ('00000000-0000-0000-0000-0000000000c1', 'client', 'Test Client'),
  ('00000000-0000-0000-0000-0000000000c2', 'client', 'Second Client'),
  ('00000000-0000-0000-0000-0000000000c3', 'client', 'Bank Client'),
  ('00000000-0000-0000-0000-0000000000c4', 'client', 'Two Packs'),
  ('00000000-0000-0000-0000-0000000000c5', 'client', 'Primary End'),
  ('00000000-0000-0000-0000-0000000000c6', 'client', 'Member Client'),
  ('00000000-0000-0000-0000-0000000000aa', 'coach', 'Coach One'),
  ('00000000-0000-0000-0000-0000000000ee', 'owner', 'Owner Person');

insert into public.membership_plans (id, data) values
  ('pkg', '{"kind":"package","name":"20 One-on-One","maxSessions":20}'),
  ('pkg36', '{"kind":"package","name":"36 One-on-One","maxSessions":36}'),
  ('mem', '{"kind":"membership","name":"8 Sessions","maxSessions":8}');

insert into public.clients (profile_id, membership_plan_id, plans, stripe_subscription_id, billing_anchor_day) values
  ('00000000-0000-0000-0000-0000000000c1', 'pkg',
    '[{"planId":"pkg","status":"active","startDate":"2026-01-01","maxSessionsOverride":2}]',
    'sub_pkg_should_stay', 15),
  ('00000000-0000-0000-0000-0000000000c2', 'pkg',
    '[{"planId":"pkg","status":"active","startDate":"2026-02-01","maxSessionsOverride":1}]',
    null, null),
  ('00000000-0000-0000-0000-0000000000c3', 'pkg',
    '[{"planId":"pkg","status":"active","startDate":"2026-02-01","paymentIntentId":"pi_bank","maxSessionsOverride":0}]',
    null, null),
  ('00000000-0000-0000-0000-0000000000c4', 'pkg36',
    '[{"planId":"pkg","status":"active","startDate":"2026-01-01","entryId":"old20","maxSessionsOverride":1},{"planId":"pkg36","status":"active","startDate":"2026-12-30","entryId":"new36","primary":true,"maxSessionsOverride":36}]',
    null, null),
  ('00000000-0000-0000-0000-0000000000c5', 'pkg',
    '[{"planId":"pkg","status":"active","startDate":"2026-01-01","entryId":"empty","primary":true,"maxSessionsOverride":0},{"planId":"pkg36","status":"active","startDate":"2026-12-30","entryId":"keep36","maxSessionsOverride":36}]',
    null, null),
  ('00000000-0000-0000-0000-0000000000c6', 'mem',
    '[{"planId":"mem","status":"active","startDate":"2026-03-20","maxSessionsOverride":2,"billingPeriodStart":"2026-12-21","billingPeriodEnd":"2027-01-21"}]',
    'sub_mem_should_stay', 21);

insert into public.merit_badges (client_id, badge_key, earned_method)
select profile_id, 'one_fitness', 'automatic' from public.clients;

insert into public.plan_payment_grants (payment_intent_id, profile_id, plan_id, status)
values ('pi_bank', '00000000-0000-0000-0000-0000000000c3', 'pkg', 'processing');

insert into public.client_notices (client_id, kind, plan_id, enrollment_start, title, body)
values ('00000000-0000-0000-0000-0000000000c2', 'package_full', 'pkg', '2026-02-01', 'Renew now', '1 left');

insert into public.bookings (client_id, trainer_id, date, slot_min, plan_id, attendance_status)
values ('00000000-0000-0000-0000-0000000000c4', '00000000-0000-0000-0000-0000000000aa', current_date - 2, 540, 'pkg', 'checked-in');

select public.scan_session_alerts();

do $$
declare
  n int;
  ends timestamptz;
  status text;
  slot text;
  badge timestamptz;
  allowance_before text;
  consumed_before text;
  left_old integer;
  left_new integer;
begin
  -- Live allowance and consumed functions were not replaced.
  select pg_get_functiondef('public.client_plan_allowance(uuid,text)'::regprocedure) into allowance_before;
  select pg_get_functiondef('public.sessions_consumed(uuid,text)'::regprocedure) into consumed_before;
  if allowance_before not like '%n_active%' then
    raise exception 'client_plan_allowance lost the live multi-entry body';
  end if;
  if consumed_before like '%YYYY-MM%' then
    raise exception 'sessions_consumed was replaced with the Dec 11 month body';
  end if;

  -- Two purchases of one plan are counted apart. The old one is used up.
  select sessions_left into left_old from public.session_entry_counts('00000000-0000-0000-0000-0000000000c4') where entry_key = 'old20';
  select sessions_left into left_new from public.session_entry_counts('00000000-0000-0000-0000-0000000000c4') where entry_key = 'new36';
  if left_old <> 0 then raise exception 'old purchase should be at 0, got %', left_old; end if;
  if left_new <> 36 then raise exception 'new purchase should keep 36, got %', left_new; end if;
  if public.client_plan_allowance('00000000-0000-0000-0000-0000000000c4', 'pkg') <> 1 then
    raise exception 'plan allowance for the old plan should stay 1';
  end if;

  -- Empty package still schedules an end even though another purchase has sessions.
  select count(*) into n from public.package_end_schedules
   where client_id = '00000000-0000-0000-0000-0000000000c4' and entry_key = 'old20' and cancelled_at is null and ended_at is null;
  if n <> 1 then raise exception 'empty purchase should still end after 48 hours'; end if;

  -- Client is not told to renew. Staff still have a queued alert.
  insert into public.client_notices (client_id, kind, plan_id, enrollment_start, title, body)
  values ('00000000-0000-0000-0000-0000000000c4', 'package_full', 'pkg', '2026-01-01', 'Renew now', 'Renew now');
  perform public.refresh_client_session_state('00000000-0000-0000-0000-0000000000c4');
  select count(*) into n from public.client_notices
   where client_id = '00000000-0000-0000-0000-0000000000c4' and kind in ('package_used_up', 'package_full') and dismissed_at is null;
  if n <> 0 then raise exception 'client must not get a Buy again or Renew now card while another purchase has sessions'; end if;
  if not exists (
    select 1 from public.session_alert_outbox
    where client_id = '00000000-0000-0000-0000-0000000000c4' and entry_key = 'old20' and threshold = '0' and notify_client = false
  ) then
    raise exception 'staff alert should still be queued';
  end if;

  -- Package with 2 left: one alert, no end clock.
  select count(*) into n from public.session_alert_outbox
   where client_id = '00000000-0000-0000-0000-0000000000c1' and threshold = '2';
  if n <> 1 then raise exception 'expected one 2-left alert, got %', n; end if;

  -- Day-one skip: package already had a renewal reminder, so skip the extra email.
  if not exists (
    select 1 from public.session_alert_outbox
    where client_id = '00000000-0000-0000-0000-0000000000c2' and skip_client_email and threshold = '2'
  ) then
    raise exception 'repeat low-session email should be skipped';
  end if;

  -- Processing bank payment from plan_payment_grants does not start an end.
  select count(*) into n from public.package_end_schedules
   where client_id = '00000000-0000-0000-0000-0000000000c3' and cancelled_at is null and ended_at is null;
  if n <> 0 then raise exception 'a processing bank payment must not schedule an end'; end if;

  -- Membership at 2 this billing period is alerted and never ended.
  select count(*) into n from public.package_end_schedules where client_id = '00000000-0000-0000-0000-0000000000c6';
  if n <> 0 then raise exception 'a membership must never be scheduled to end'; end if;
  select count(*) into n from public.session_alert_outbox
   where client_id = '00000000-0000-0000-0000-0000000000c6' and threshold = '2' and plan_kind = 'membership';
  if n <> 1 then raise exception 'membership at 2 should alert once'; end if;

  -- Check-in uses the package. Two check-ins on an allowance of 2 lands at 0.
  insert into public.bookings (client_id, trainer_id, date, slot_min, plan_id, attendance_status)
  values
    ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000aa', current_date - 3, 540, 'pkg', 'checked-in'),
    ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000aa', current_date - 1, 540, 'pkg', 'no-show');
  select ends_at into ends from public.package_end_schedules
   where client_id = '00000000-0000-0000-0000-0000000000c1' and cancelled_at is null and ended_at is null;
  if ends is null then raise exception 'used-up package should be scheduled'; end if;

  -- Staff put sessions back on that same entry. The end is cancelled.
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ee', true);
  update public.clients
     set plans = '[{"planId":"pkg","status":"active","startDate":"2026-01-01","maxSessionsOverride":8}]'
   where profile_id = '00000000-0000-0000-0000-0000000000c1';
  select count(*) into n from public.package_end_schedules
   where client_id = '00000000-0000-0000-0000-0000000000c1' and cancelled_at is null and ended_at is null;
  if n <> 0 then raise exception 'raising the count on that entry must cancel the end'; end if;
  select count(*) into n from public.plan_session_adjustments
   where client_id = '00000000-0000-0000-0000-0000000000c1';
  if n <> 1 then raise exception 'the staff edit should be logged once, got %', n; end if;

  -- Back to 0, then end it. Only one package, so the slot clears and the badge revokes.
  update public.clients
     set plans = '[{"planId":"pkg","status":"active","startDate":"2026-01-01","maxSessionsOverride":2}]'
   where profile_id = '00000000-0000-0000-0000-0000000000c1';
  update public.package_end_schedules
     set ends_at = now() - interval '1 hour', cancelled_at = null
   where client_id = '00000000-0000-0000-0000-0000000000c1';
  perform public.apply_due_package_ends();
  select plans->0->>'status', membership_plan_id into status, slot
  from public.clients where profile_id = '00000000-0000-0000-0000-0000000000c1';
  if status is distinct from 'ended' then raise exception 'the package should be marked ended'; end if;
  if slot is not null then raise exception 'with no other plan the slot should clear'; end if;
  if public.client_plan_allowance('00000000-0000-0000-0000-0000000000c1', 'pkg') <> 0 then
    raise exception 'an ended package grants no sessions';
  end if;

  -- Ending the primary empty package promotes the purchase that still has sessions.
  update public.package_end_schedules
     set ends_at = now() - interval '1 hour'
   where client_id = '00000000-0000-0000-0000-0000000000c5';
  perform public.apply_due_package_ends();
  select membership_plan_id into slot from public.clients where profile_id = '00000000-0000-0000-0000-0000000000c5';
  if slot is distinct from 'pkg36' then raise exception 'primary end should promote the package with sessions, got %', slot; end if;
  select revoked_at into badge from public.merit_badges
   where client_id = '00000000-0000-0000-0000-0000000000c5' and badge_key = 'one_fitness';
  if badge is not null then raise exception 'badge must stay while the client still holds a plan'; end if;
  if exists (select 1 from public.gym_membership_pending where client_id = '00000000-0000-0000-0000-0000000000c5') then
    raise exception 'ending a package must not queue an EnrichFit cancel';
  end if;
  if (select plans->0->>'status' from public.clients where profile_id = '00000000-0000-0000-0000-0000000000c5') is distinct from 'ended' then
    raise exception 'the empty primary should be ended';
  end if;
  if (select stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-0000000000c6')
       is distinct from 'sub_mem_should_stay' then
    raise exception 'membership billing id must stay';
  end if;

  -- Calendar expiry can still cancel an open end by plan and start date.
  insert into public.package_end_schedules (client_id, entry_key, plan_id, enrollment_start, ends_at)
  values ('00000000-0000-0000-0000-0000000000c2', 'legacy:pkg:2026-02-01:0', 'pkg', '2026-02-01', now() + interval '2 days')
  on conflict (client_id, entry_key) do nothing;
  update public.package_end_schedules
     set cancelled_at = coalesce(cancelled_at, now())
   where client_id = '00000000-0000-0000-0000-0000000000c2'
     and plan_id = 'pkg'
     and enrollment_start = '2026-02-01'
     and ended_at is null;
  if (select cancelled_at from public.package_end_schedules
        where client_id = '00000000-0000-0000-0000-0000000000c2' and entry_key = 'legacy:pkg:2026-02-01:0') is null then
    raise exception 'expiry update by plan and start date must still find the schedule';
  end if;
end $$;

-- Grants stay closed to anon. Authenticated may call the owner RPCs.
do $$
begin
  if has_function_privilege('anon', 'public.scan_session_alerts()', 'execute') then
    raise exception 'anon must not execute scan_session_alerts';
  end if;
  if has_function_privilege('authenticated', 'public.scan_session_alerts()', 'execute') then
    raise exception 'authenticated must not execute scan_session_alerts';
  end if;
  if not has_function_privilege('authenticated', 'public.package_end_label(uuid,text)', 'execute') then
    raise exception 'authenticated owner RPC package_end_label must stay callable';
  end if;
end $$;

-- A check-in outside the paid membership window does not use this cycle.
insert into public.bookings (client_id, date, slot_min, plan_id, attendance_status)
values ('00000000-0000-0000-0000-0000000000c6', '2026-12-10', 600, 'mem', 'checked-in');
do $$
declare
  left_n integer;
begin
  select sessions_left into left_n
  from public.session_entry_counts('00000000-0000-0000-0000-0000000000c6');
  if left_n <> 2 then
    raise exception 'a check-in before the paid window must not use this cycle, left %', left_n;
  end if;
end $$;

-- When sync_primary_membership is present, ending a package reuses it.
create or replace function public.sync_primary_membership(p_client uuid)
returns boolean language plpgsql as $$
begin
  update public.clients
     set membership_plan_id = 'pkg36',
         plans = (
           select jsonb_agg(
             case when e->>'entryId' = 'keep36' then e || '{"primary":true}'::jsonb
                  else e - 'primary' end
           )
           from jsonb_array_elements(plans) e
         )
   where profile_id = p_client;
  return true;
end;
$$;

update public.clients
   set membership_plan_id = 'pkg',
       plans = '[{"planId":"pkg","status":"active","startDate":"2026-01-01","entryId":"sync-empty","primary":true,"maxSessionsOverride":0},{"planId":"pkg36","status":"active","startDate":"2026-12-30","entryId":"keep36","maxSessionsOverride":36}]'
 where profile_id = '00000000-0000-0000-0000-0000000000c5';
insert into public.package_end_schedules (client_id, entry_key, plan_id, enrollment_start, ends_at)
values ('00000000-0000-0000-0000-0000000000c5', 'sync-empty', 'pkg', '2026-01-01', now() - interval '1 hour')
on conflict (client_id, entry_key) do update
  set ends_at = excluded.ends_at, ended_at = null, cancelled_at = null;
select public.apply_due_package_ends();
do $$
begin
  if (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-0000000000c5') is distinct from 'pkg36' then
    raise exception 'present sync_primary_membership should be reused';
  end if;
end $$;

-- Rebuy while the old purchase still has room: the next session stays on the old one.
insert into public.profiles (id, role, name) values
  ('00000000-0000-0000-0000-0000000000c7', 'client', 'Rebuy Client'),
  ('00000000-0000-0000-0000-0000000000c8', 'client', 'Ended Rebuy');
insert into public.membership_plans (id, data) values
  ('pack8', '{"kind":"package","name":"8 pack","maxSessions":8}')
on conflict (id) do nothing;
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('00000000-0000-0000-0000-0000000000c7', 'pack8',
   '[{"planId":"pack8","status":"active","startDate":"2026-11-08","entryId":"old8","primary":true,"maxSessionsOverride":8}]');
insert into public.bookings (client_id, date, slot_min, plan_id, attendance_status) values
  ('00000000-0000-0000-0000-0000000000c7', '2026-11-09', 600, 'pack8', 'checked-in'),
  ('00000000-0000-0000-0000-0000000000c7', '2026-11-11', 600, 'pack8', 'checked-in'),
  ('00000000-0000-0000-0000-0000000000c7', '2026-11-16', 600, 'pack8', 'checked-in'),
  ('00000000-0000-0000-0000-0000000000c7', '2026-11-23', 600, 'pack8', 'checked-in'),
  ('00000000-0000-0000-0000-0000000000c7', '2026-11-30', 600, 'pack8', 'checked-in'),
  ('00000000-0000-0000-0000-0000000000c7', '2026-12-07', 600, 'pack8', 'checked-in');
update public.clients
   set plans = '[{"planId":"pack8","status":"active","startDate":"2026-11-08","entryId":"old8","primary":true,"maxSessionsOverride":8},{"planId":"pack8","status":"active","startDate":"2026-12-07","entryId":"new8","maxSessionsOverride":8}]'
 where profile_id = '00000000-0000-0000-0000-0000000000c7';
insert into public.bookings (id, client_id, date, slot_min, plan_id, attendance_status)
values ('10000000-0000-0000-0000-0000000000c7', '00000000-0000-0000-0000-0000000000c7', '2026-12-20', 600, 'pack8', 'checked-in');
do $$
declare
  old_used int;
  new_used int;
begin
  select count(*) into old_used from public.package_booking_entries
   where client_id = '00000000-0000-0000-0000-0000000000c7' and entry_key = 'old8';
  select count(*) into new_used from public.package_booking_entries
   where client_id = '00000000-0000-0000-0000-0000000000c7' and entry_key = 'new8';
  if old_used <> 7 or new_used <> 0 then
    raise exception 'session after rebuy should stay on the old purchase, old % new %', old_used, new_used;
  end if;
  update public.bookings set attendance_status = null
   where id = '10000000-0000-0000-0000-0000000000c7';
  if (select entry_key from public.package_booking_entries where booking_id = '10000000-0000-0000-0000-0000000000c7') <> 'old8' then
    raise exception 'undoing a check-in must leave the booking on the same purchase';
  end if;
end $$;

-- After the old purchase ends, its bookings stay on it.
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('00000000-0000-0000-0000-0000000000c8', 'pack8',
   '[{"planId":"pack8","status":"active","startDate":"2026-11-08","entryId":"gone8","maxSessionsOverride":8}]');
insert into public.bookings (client_id, date, slot_min, plan_id, attendance_status) values
  ('00000000-0000-0000-0000-0000000000c8', '2026-11-09', 600, 'pack8', 'checked-in'),
  ('00000000-0000-0000-0000-0000000000c8', '2026-12-07', 600, 'pack8', 'checked-in');
update public.clients
   set plans = '[{"planId":"pack8","status":"ended","startDate":"2026-11-08","entryId":"gone8","maxSessionsOverride":8},{"planId":"pack8","status":"active","startDate":"2026-12-07","entryId":"fresh8","maxSessionsOverride":8}]'
 where profile_id = '00000000-0000-0000-0000-0000000000c8';
insert into public.bookings (client_id, date, slot_min, plan_id, attendance_status)
values ('00000000-0000-0000-0000-0000000000c8', '2026-12-14', 600, 'pack8', 'checked-in');
do $$
begin
  if public.sessions_consumed('00000000-0000-0000-0000-0000000000c8', 'pack8') <> 1 then
    raise exception 'ended purchase sessions must not count on the new one, got %',
      public.sessions_consumed('00000000-0000-0000-0000-0000000000c8', 'pack8');
  end if;
  -- Dropping keys an old app does not know must not move the count.
  update public.clients
     set plans = '[{"planId":"pack8","status":"ended","startDate":"2026-11-08","entryId":"gone8"},{"planId":"pack8","status":"active","startDate":"2026-12-07","entryId":"fresh8","maxSessionsOverride":8}]'
   where profile_id = '00000000-0000-0000-0000-0000000000c8';
  if public.sessions_consumed('00000000-0000-0000-0000-0000000000c8', 'pack8') <> 1 then
    raise exception 'rewriting plans must not move attributed sessions';
  end if;
end $$;

select 'all session-low checks passed' as result;
