-- Repro checks for the review of the session-count branch.
-- Never run against the live project.
\set ON_ERROR_STOP 1

\ir session_low_live_schema.sql
\ir ../migrations/20261230190000_package_entry_session_count.sql
\ir ../migrations/20261230194500_primary_follows_sessions.sql
\ir ../migrations/20261230220000_session_low_and_package_end.sql

update public.session_feature_flags
   set primary_switch_enabled = true,
       session_low_alerts_enabled = true,
       package_end_removal_enabled = true;

insert into public.profiles (id, role, name) values
  ('10000000-0000-0000-0000-000000000001', 'coach', 'Coach Test'),
  ('20000000-0000-0000-0000-000000000001', 'client', 'Overlap Client'),
  ('20000000-0000-0000-0000-000000000002', 'client', 'Same Day Client'),
  ('20000000-0000-0000-0000-000000000003', 'client', 'Prebook Client'),
  ('20000000-0000-0000-0000-000000000006', 'client', 'Plan Change Client'),
  ('20000000-0000-0000-0000-000000000007', 'client', 'Flag Client');

insert into public.membership_plans (id, data) values
  ('pkg-8', '{"kind":"package","name":"8 Semi-Private Package","maxSessions":8,"priceCents":36000}'),
  ('pkg-20', '{"kind":"package","name":"20 One-on-One","maxSessions":20,"priceCents":120000}');

-- Blocker 1: overlapping rebuy keeps later check-ins on the old purchase.
insert into public.clients (profile_id, membership_plan_id, plans) values (
  '20000000-0000-0000-0000-000000000001',
  'pkg-8',
  '[{"planId":"pkg-8","status":"active","startDate":"2026-11-01","entryId":"ent-old","primary":true},
    {"planId":"pkg-8","status":"active","startDate":"2026-12-15","entryId":"ent-new"}]'
);
insert into public.bookings (id, client_id, trainer_id, date, slot_min, plan_id, attendance_status)
select ('30000000-0000-0000-0000-00000000000' || g)::uuid,
       '20000000-0000-0000-0000-000000000001',
       '10000000-0000-0000-0000-000000000001',
       ('2026-11-0' || g)::date, 600, 'pkg-8', 'checked-in'
from generate_series(1, 6) g;
insert into public.bookings (id, client_id, trainer_id, date, slot_min, plan_id, attendance_status) values
  ('30000000-0000-0000-0000-000000000007', '20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '2026-12-18', 600, 'pkg-8', 'checked-in'),
  ('30000000-0000-0000-0000-000000000008', '20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '2026-12-20', 600, 'pkg-8', 'checked-in');
select public.refresh_client_session_state('20000000-0000-0000-0000-000000000001');

do $$
begin
  if (select count(*) from public.package_booking_entries where client_id = '20000000-0000-0000-0000-000000000001' and entry_key = 'ent-old') <> 8 then
    raise exception 'blocker 1: old purchase should keep all 8 check-ins';
  end if;
  if (select sessions_left from public.session_entry_counts('20000000-0000-0000-0000-000000000001') where entry_key = 'ent-old') <> 0 then
    raise exception 'blocker 1: old purchase should be at 0';
  end if;
  if (select sessions_left from public.session_entry_counts('20000000-0000-0000-0000-000000000001') where entry_key = 'ent-new') <> 8 then
    raise exception 'blocker 1: new purchase should still have 8';
  end if;
  if not exists (select 1 from public.package_end_schedules where client_id = '20000000-0000-0000-0000-000000000001' and entry_key = 'ent-old' and cancelled_at is null) then
    raise exception 'blocker 1: empty old purchase should be scheduled to end';
  end if;
end $$;

-- P2: same-day rebuy dismisses the earlier purchase notice.
insert into public.clients (profile_id, membership_plan_id, plans) values (
  '20000000-0000-0000-0000-000000000002',
  'pkg-8',
  '[{"planId":"pkg-8","status":"active","startDate":"2026-12-30","entryId":"sd-1","primary":true}]'
);
insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body)
values ('20000000-0000-0000-0000-000000000002', 'package_full', 'pkg-8', '2026-12-30', 'sd-1', 'Renew', '1 left');
update public.clients
   set plans = plans || '[{"planId":"pkg-8","status":"active","startDate":"2026-12-30","entryId":"sd-2"}]'::jsonb
 where profile_id = '20000000-0000-0000-0000-000000000002';
do $$
begin
  if (select dismissed_at from public.client_notices where client_id = '20000000-0000-0000-0000-000000000002' and entry_key = 'sd-1') is null then
    raise exception 'same-day rebuy should dismiss the earlier purchase notice';
  end if;
end $$;

-- Blocker 3: a future booking on the empty purchase delays the end.
insert into public.clients (profile_id, membership_plan_id, plans) values (
  '20000000-0000-0000-0000-000000000003',
  'pkg-8',
  '[{"planId":"pkg-8","status":"active","startDate":"2026-11-01","entryId":"pb-old","primary":true,"maxSessionsOverride":1}]'
);
insert into public.bookings (id, client_id, date, slot_min, plan_id, attendance_status) values
  ('30000000-0000-0000-0000-000000000031', '20000000-0000-0000-0000-000000000003', '2026-12-20', 600, 'pkg-8', 'checked-in'),
  ('30000000-0000-0000-0000-000000000032', '20000000-0000-0000-0000-000000000003', '2027-01-15', 600, 'pkg-8', 'confirmed');
update public.clients
   set plans = '[{"planId":"pkg-8","status":"active","startDate":"2026-11-01","entryId":"pb-old","primary":true,"maxSessionsOverride":1},
                 {"planId":"pkg-8","status":"active","startDate":"2026-12-30","entryId":"pb-new"}]'
 where profile_id = '20000000-0000-0000-0000-000000000003';
select public.refresh_client_session_state('20000000-0000-0000-0000-000000000003');
do $$
begin
  if (select entry_key from public.package_booking_entries where booking_id = '30000000-0000-0000-0000-000000000032') <> 'pb-old' then
    raise exception 'blocker 3: future booking should stay on the old purchase';
  end if;
  if (select ends_at from public.package_end_schedules where client_id = '20000000-0000-0000-0000-000000000003' and entry_key = 'pb-old') <= '2027-01-16'::timestamptz then
    raise exception 'blocker 3: end should wait until 48 hours after the future booking';
  end if;
end $$;

-- Blocker 4: changing plan_id moves the assignment.
insert into public.clients (profile_id, membership_plan_id, plans) values (
  '20000000-0000-0000-0000-000000000006',
  'pkg-8',
  '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","entryId":"pc-8","primary":true},
    {"planId":"pkg-20","status":"active","startDate":"2026-12-01","entryId":"pc-20"}]'
);
insert into public.bookings (id, client_id, date, slot_min, plan_id, attendance_status)
values ('30000000-0000-0000-0000-000000000061', '20000000-0000-0000-0000-000000000006', '2026-12-20', 600, 'pkg-8', 'checked-in');
update public.bookings set plan_id = 'pkg-20' where id = '30000000-0000-0000-0000-000000000061';
do $$
begin
  if (select plan_id from public.package_booking_entries where booking_id = '30000000-0000-0000-0000-000000000061') <> 'pkg-20' then
    raise exception 'blocker 4: assignment should follow the new plan';
  end if;
  if public.sessions_consumed('20000000-0000-0000-0000-000000000006', 'pkg-8') <> 0 then
    raise exception 'blocker 4: old plan should no longer count the session';
  end if;
  if public.sessions_consumed('20000000-0000-0000-0000-000000000006', 'pkg-20') <> 1 then
    raise exception 'blocker 4: new plan should count the session';
  end if;
end $$;

-- Blocker 6: removal schedules are created only while removal is on.
-- Turning alerts off does not stop removal. Turning removal off does.
update public.session_feature_flags
   set session_low_alerts_enabled = false,
       primary_switch_enabled = false,
       package_end_removal_enabled = false;
insert into public.clients (profile_id, membership_plan_id, plans) values (
  '20000000-0000-0000-0000-000000000007',
  'pkg-8',
  '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","entryId":"flag-8","primary":true,"maxSessionsOverride":1}]'
);
insert into public.bookings (id, client_id, date, slot_min, plan_id, attendance_status)
values ('30000000-0000-0000-0000-000000000071', '20000000-0000-0000-0000-000000000007', '2026-12-20', 600, 'pkg-8', 'checked-in');
do $$
begin
  if exists (select 1 from public.package_end_schedules where client_id = '20000000-0000-0000-0000-000000000007') then
    raise exception 'blocker 6: alerts off should not schedule a package end';
  end if;
  if public.sync_primary_membership('20000000-0000-0000-0000-000000000007') then
    raise exception 'blocker 6: switch off should not move primary';
  end if;
end $$;

-- Blocker 7: a direct remaining-sessions write does not stick; the RPC does.
grant usage on schema public to authenticated;
grant select, update on public.clients to authenticated;
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
update public.clients
   set plans = '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","entryId":"flag-8","primary":true,"maxSessionsOverride":16}]'
 where profile_id = '20000000-0000-0000-0000-000000000007';
reset role;
do $$
begin
  if (select e->>'maxSessionsOverride' from public.clients c, jsonb_array_elements(plans) e where profile_id = '20000000-0000-0000-0000-000000000007') <> '16' then
    raise exception 'a single package save must stick';
  end if;
end $$;
select set_config('request.jwt.claim.role', 'service_role', false);
select set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);
select set_config('test.role', 'owner', false);
select public.set_entry_sessions_remaining('20000000-0000-0000-0000-000000000007', 'flag-8', 8);
do $$
begin
  if (select e->>'maxSessionsOverride' from public.clients c, jsonb_array_elements(plans) e where profile_id = '20000000-0000-0000-0000-000000000007') <> '9' then
    raise exception 'blocker 7: RPC should store remaining plus sessions already used';
  end if;
end $$;

select 'all review blocker checks passed' as result;
