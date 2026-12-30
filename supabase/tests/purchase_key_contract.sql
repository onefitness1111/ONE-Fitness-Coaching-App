-- Feeds the committed Dart purchase keys into the real SQL.
-- Run from the repository root. Never run against the live project.
\set ON_ERROR_STOP 1

\ir session_low_live_schema.sql
create table if not exists public.platform_settings (id text primary key, data jsonb);
insert into public.platform_settings (id, data) values ('global', '{}'::jsonb) on conflict do nothing;
\ir ../migrations/20261230190000_package_entry_session_count.sql

create temp table dart_keys (payload jsonb);
\copy dart_keys (payload) from 'supabase/tests/purchase_keys.json'

do $$
declare
  item jsonb;
  sql_key text;
begin
  for item in select payload from dart_keys
  loop
    sql_key := public.package_entry_match_key(item->'entry', (item->>'index')::int);
    if sql_key is distinct from item->>'key' then
      raise exception 'key mismatch for %: dart % sql %', item->>'name', item->>'key', sql_key;
    end if;
  end loop;
end $$;

insert into public.profiles (id, role, name) values
  ('30000000-0000-0000-0000-000000000001', 'owner', 'Owner');
insert into public.membership_plans (id, data) values
  ('pkg-8', '{"kind":"package","name":"8 Pack","maxSessions":8}');

-- One client per dated Dart key. Three checked-in visits, then save remaining 5.
do $$
declare
  item jsonb;
  client_id uuid;
  n int := 0;
  booking_id uuid;
  left_n int;
  override text;
begin
  for item in
    select payload from dart_keys
    where payload->>'name' <> 'legacy-no-start'
  loop
    n := n + 1;
    client_id := ('30000000-0000-0000-0000-00000000002' || n::text)::uuid;
    insert into public.profiles (id, role, name) values (client_id, 'client', item->>'name');
    insert into public.clients (profile_id, membership_plan_id, plans)
    values (client_id, 'pkg-8', jsonb_build_array(item->'entry'));
    for i in 1..3 loop
      insert into public.bookings (client_id, date, slot_min, plan_id, attendance_status)
      values (client_id, '2026-12-02', 600 + i, 'pkg-8', 'checked-in')
      returning id into booking_id;
    end loop;
    perform set_config('request.jwt.claim.sub', '30000000-0000-0000-0000-000000000001', true);
    perform set_config('test.role', 'owner', true);
    perform public.set_entry_sessions_remaining(client_id, item->>'key', 5);
    select e->>'maxSessionsOverride' into override
      from public.clients c, jsonb_array_elements(c.plans) e
     where c.profile_id = client_id;
    select sessions_left into left_n
      from public.session_entry_counts(client_id)
     where entry_key = item->>'key';
    if override <> '8' or left_n <> 5 then
      raise exception 'save failed for %: override % left %', item->>'name', override, left_n;
    end if;
  end loop;
end $$;

-- The old app key includes the payment id. Installed cancel and count
-- callers still send it. It resolves the one matching purchase and saves
-- remaining 5. The stored override is remaining plus the session already used.
insert into public.profiles (id, role, name) values
  ('30000000-0000-0000-0000-000000000099', 'client', 'Old Key');
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('30000000-0000-0000-0000-000000000099', 'pkg-8',
   '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","paymentIntentId":"pi_123","primary":true,"maxSessionsOverride":8}]');
insert into public.bookings (client_id, date, slot_min, plan_id, attendance_status) values
  ('30000000-0000-0000-0000-000000000099', '2026-12-02', 700, 'pkg-8', 'checked-in');
select set_config('request.jwt.claim.sub', '30000000-0000-0000-0000-000000000001', false);
select set_config('test.role', 'owner', false);
select public.set_entry_sessions_remaining(
  '30000000-0000-0000-0000-000000000099',
  'legacy:pkg-8:2026-12-01:pi_123:0',
  5
);
do $$
begin
  if (select e->>'maxSessionsOverride' from public.clients c, jsonb_array_elements(plans) e
      where profile_id = '30000000-0000-0000-0000-000000000099') <> '6' then
    raise exception 'payment-inclusive key did not save remaining plus the used session';
  end if;
  if (select sessions_left from public.session_entry_counts('30000000-0000-0000-0000-000000000099')
      where entry_key = 'legacy:pkg-8:2026-12-01:0') <> 5 then
    raise exception 'payment-inclusive key did not leave 5 sessions';
  end if;
end $$;

-- Two purchases of the same plan and start date stay independent on dismiss.
insert into public.profiles (id, role, name) values
  ('30000000-0000-0000-0000-000000000088', 'client', 'Same Day');
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('30000000-0000-0000-0000-000000000088', 'pkg-8',
   '[{"planId":"pkg-8","status":"ended","startDate":"2026-12-01","entryId":"old-buy"},
     {"planId":"pkg-8","status":"active","startDate":"2026-12-01","entryId":"new-buy","primary":true}]');
insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body) values
  ('30000000-0000-0000-0000-000000000088', 'package_discount', 'pkg-8', '2026-12-01', 'old-buy', 'Renew', 'old'),
  ('30000000-0000-0000-0000-000000000088', 'package_discount', 'pkg-8', '2026-12-01', 'new-buy', 'Renew', 'new'),
  ('30000000-0000-0000-0000-000000000088', 'package_discount', 'pkg-8', '2026-12-01', '', 'Renew', 'legacy');
select set_config('request.jwt.claim.sub', '30000000-0000-0000-0000-000000000088', false);
select public.dismiss_package_renewal('pkg-8', '2026-12-01', 'package_discount', 'new-buy');
do $$
begin
  if not exists (
    select 1 from public.client_notices
    where client_id = '30000000-0000-0000-0000-000000000088' and entry_key = 'new-buy' and dismissed_at is not null and forfeited
  ) then
    raise exception 'dismiss missed the named purchase';
  end if;
  if exists (
    select 1 from public.client_notices
    where client_id = '30000000-0000-0000-0000-000000000088' and entry_key in ('old-buy', '') and dismissed_at is not null
  ) then
    raise exception 'dismiss touched another purchase or a shared legacy notice';
  end if;
end $$;

-- A dismiss with no purchase key resolves the one matching purchase and
-- records that purchase key. A notice stored with a blank key is a
-- different row and stays open.
insert into public.profiles (id, role, name) values
  ('30000000-0000-0000-0000-000000000077', 'client', 'Legacy Notice');
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('30000000-0000-0000-0000-000000000077', 'pkg-8',
   '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","primary":true}]');
insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body) values
  ('30000000-0000-0000-0000-000000000077', 'package_full', 'pkg-8', '2026-12-01', '', 'Renew', 'legacy');
select set_config('request.jwt.claim.sub', '30000000-0000-0000-0000-000000000077', false);
select public.dismiss_package_renewal('pkg-8', '2026-12-01', 'package_full');
do $$
begin
  if not exists (
    select 1 from public.client_notices
    where client_id = '30000000-0000-0000-0000-000000000077'
      and entry_key = 'legacy:pkg-8:2026-12-01:0'
      and dismissed_at is not null
  ) then
    raise exception 'dismiss did not record the resolved purchase key';
  end if;
  if exists (
    select 1 from public.client_notices
    where client_id = '30000000-0000-0000-0000-000000000077' and entry_key = '' and dismissed_at is not null
  ) then
    raise exception 'dismiss closed a notice stored under a blank key';
  end if;
end $$;

-- Stale notices dismiss without a duplicate-key error, and a second call stays dismissed.
insert into public.profiles (id, role, name) values
  ('30000000-0000-0000-0000-000000000066', 'client', 'Stale Notice');
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('30000000-0000-0000-0000-000000000066', 'pkg-8',
   '[{"planId":"pkg-8","status":"ended","startDate":"2026-11-08","entryId":"ended-buy"},
     {"planId":"pkg-8","status":"active","startDate":"2026-12-07","entryId":"later-buy","primary":true}]');
insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body) values
  ('30000000-0000-0000-0000-000000000066', 'package_discount', 'pkg-8', '2026-11-08', 'ended-buy', 'Renew', 'ended'),
  ('30000000-0000-0000-0000-000000000066', 'package_full', 'pkg-8', '2026-10-01', '', 'Renew', 'blank');
select set_config('request.jwt.claim.sub', '30000000-0000-0000-0000-000000000066', false);
select public.dismiss_package_renewal('pkg-8', '2026-11-08', 'package_discount', 'ended-buy');
select public.dismiss_package_renewal('pkg-8', '2026-11-08', 'package_discount', 'ended-buy');
do $$
begin
  begin
    perform public.dismiss_package_renewal('pkg-8', '2026-10-01', 'package_full');
    raise exception 'dismiss with no matching purchase was accepted';
  exception
    when others then
      if sqlerrm = 'dismiss with no matching purchase was accepted' then
        raise;
      end if;
      if sqlerrm not like '%Update the app to close this reminder%' then
        raise exception 'unexpected unmatched dismiss error: %', sqlerrm;
      end if;
  end;
  if (select dismissed_at from public.client_notices where client_id = '30000000-0000-0000-0000-000000000066' and entry_key = 'ended-buy') is null then
    raise exception 'stale notice was not dismissed';
  end if;
  if (select dismissed_at from public.client_notices where client_id = '30000000-0000-0000-0000-000000000066' and entry_key = '') is not null then
    raise exception 'unmatched dismiss closed the blank notice';
  end if;
  if (select count(*) from public.client_notices where client_id = '30000000-0000-0000-0000-000000000066') <> 2 then
    raise exception 'stale dismiss inserted another notice';
  end if;
end $$;

-- Changing start date and remaining sessions together on a rebought legacy package is rejected.
insert into public.profiles (id, role, name) values
  ('30000000-0000-0000-0000-000000000055', 'client', 'Guard Rebuy');
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('30000000-0000-0000-0000-000000000055', 'pkg-8',
   '[{"planId":"pkg-8","status":"ended","startDate":"2026-10-01","paymentIntentId":"pi_old"},
     {"planId":"pkg-8","status":"active","startDate":"2026-12-01","paymentIntentId":"pi_new","primary":true,"maxSessionsOverride":8}]');
grant usage on schema public, auth to authenticated;
grant select, update on public.clients to authenticated;
grant execute on function auth.uid() to authenticated;
grant execute on function auth.role() to authenticated;
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.sub', '30000000-0000-0000-0000-000000000001', false);
select set_config('test.role', 'owner', false);
do $$
begin
  begin
    update public.clients
       set plans = '[{"planId":"pkg-8","status":"ended","startDate":"2026-10-01","paymentIntentId":"pi_old"},
                     {"planId":"pkg-8","status":"active","startDate":"2026-12-15","paymentIntentId":"pi_new","primary":true,"maxSessionsOverride":16}]'
     where profile_id = '30000000-0000-0000-0000-000000000055';
    raise exception 'start date and remaining sessions changed together';
  exception when others then
    if sqlerrm not like '%rebought package%' then
      raise;
    end if;
  end;
end $$;
update public.clients
   set plans = '[{"planId":"pkg-8","status":"ended","startDate":"2026-10-01","paymentIntentId":"pi_old"},
                 {"planId":"pkg-8","status":"active","startDate":"2026-12-15","paymentIntentId":"pi_new","primary":true,"maxSessionsOverride":8}]'
 where profile_id = '30000000-0000-0000-0000-000000000055';
reset role;
do $$
begin
  if (select plans->1->>'startDate' from public.clients where profile_id = '30000000-0000-0000-0000-000000000055') <> '2026-12-15' then
    raise exception 'start date edit alone did not stick';
  end if;
end $$;

-- Shared payment id, including none, and a payment id change in the same write.
insert into public.profiles (id, role, name) values
  ('30000000-0000-0000-0000-000000000044', 'client', 'Shared Pay');
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('30000000-0000-0000-0000-000000000044', 'pkg-8',
   '[{"planId":"pkg-8","status":"ended","startDate":"2026-10-01"},
     {"planId":"pkg-8","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8}]');
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('test.role', 'owner', false);
do $$
begin
  begin
    update public.clients
       set plans = '[{"planId":"pkg-8","status":"ended","startDate":"2026-10-01"},
                     {"planId":"pkg-8","status":"active","startDate":"2026-12-15","primary":true,"maxSessionsOverride":16}]'
     where profile_id = '30000000-0000-0000-0000-000000000044';
    raise exception 'shared payment rebuy save should have failed';
  exception when others then
    if sqlerrm not like '%rebought package%' then raise; end if;
  end;
  begin
    update public.clients
       set plans = '[{"planId":"pkg-8","status":"ended","startDate":"2026-10-01"},
                     {"planId":"pkg-8","status":"active","startDate":"2026-12-01","paymentIntentId":"pi_changed","primary":true,"maxSessionsOverride":16}]'
     where profile_id = '30000000-0000-0000-0000-000000000044';
    raise exception 'payment change rebuy save should have failed';
  exception when others then
    if sqlerrm not like '%rebought package%' then raise; end if;
  end;
end $$;
update public.clients
   set plans = plans || '[{"planId":"pkg-8","status":"active","startDate":"2026-12-20","maxSessionsOverride":4}]'::jsonb
 where profile_id = '30000000-0000-0000-0000-000000000044';
reset role;
do $$
begin
  if jsonb_array_length((select plans from public.clients where profile_id = '30000000-0000-0000-0000-000000000044')) <> 3 then
    raise exception 'appending a purchase was blocked';
  end if;
end $$;

-- Staff adding a second purchase of the same package must stick.
-- App shape from withPlanAllowance: planId, status, startDate, maxSessionsOverride, no entryId.
-- Grant shape from bankPaymentGrant: those fields plus entryId, and startedAt on this branch.
insert into public.profiles (id, role, name) values
  ('30000000-0000-0000-0000-000000000033', 'client', 'Add Rebuy');
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('30000000-0000-0000-0000-000000000033', 'pkg-8',
   '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8}]');
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('test.role', 'owner', false);
do $$
declare
  payload jsonb;
begin
  foreach payload in array array[
    '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8},
      {"planId":"pkg-8","status":"active","startDate":"2026-12-30","maxSessionsOverride":4}]'::jsonb,
    '[{"planId":"pkg-8","status":"active","startDate":"2026-12-30","maxSessionsOverride":4},
      {"planId":"pkg-8","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8}]'::jsonb,
    '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8},
      {"planId":"pkg-8","status":"active","startDate":"2026-12-01","maxSessionsOverride":4}]'::jsonb,
    '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8},
      {"planId":"pkg-8","status":"active","startDate":"2026-12-30"}]'::jsonb,
    '[{"planId":"pkg-8","status":"ended","startDate":"2026-12-01","maxSessionsOverride":8},
      {"planId":"pkg-8","status":"active","startDate":"2026-12-30","maxSessionsOverride":4}]'::jsonb,
    '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8},
      {"planId":"pkg-8","status":"active","startDate":"2026-12-30","entryId":"grant-main","maxSessionsOverride":8}]'::jsonb,
    '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8},
      {"planId":"pkg-8","status":"active","startDate":"2026-12-30","startedAt":"2026-12-30T12:00:00.000Z","entryId":"grant-branch","maxSessionsOverride":8}]'::jsonb
  ]
  loop
    update public.clients set plans = payload
     where profile_id = '30000000-0000-0000-0000-000000000033';
    if jsonb_array_length((select plans from public.clients where profile_id = '30000000-0000-0000-0000-000000000033')) <> 2 then
      raise exception 'adding a second purchase did not stick';
    end if;
    update public.clients
       set plans = '[{"planId":"pkg-8","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8}]'
     where profile_id = '30000000-0000-0000-0000-000000000033';
  end loop;

  update public.clients
     set plans = '[{"planId":"pkg-8","status":"ended","startDate":"2026-11-01","maxSessionsOverride":8}]'
   where profile_id = '30000000-0000-0000-0000-000000000033';
  update public.clients
     set plans = '[{"planId":"pkg-8","status":"ended","startDate":"2026-11-01","maxSessionsOverride":8},
                   {"planId":"pkg-8","status":"active","startDate":"2026-12-30","maxSessionsOverride":4}]'
   where profile_id = '30000000-0000-0000-0000-000000000033';

  update public.clients
     set plans = '[{"planId":"pkg-8","status":"cancelled","startDate":"2026-11-01","maxSessionsOverride":8}]'
   where profile_id = '30000000-0000-0000-0000-000000000033';
  update public.clients
     set plans = '[{"planId":"pkg-8","status":"active","startDate":"2026-12-30","entryId":"grant-main","maxSessionsOverride":8},
                   {"planId":"pkg-8","status":"cancelled","startDate":"2026-11-01","maxSessionsOverride":8}]'
   where profile_id = '30000000-0000-0000-0000-000000000033';
end $$;
reset role;
do $$
begin
  if jsonb_array_length((select plans from public.clients where profile_id = '30000000-0000-0000-0000-000000000033')) <> 2 then
    raise exception 'adding beside a cancelled purchase did not stick';
  end if;
end $$;

select 'purchase key contract passed' as result;
