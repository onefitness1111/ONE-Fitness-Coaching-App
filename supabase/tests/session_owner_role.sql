-- Owner-role checks with production-style auth.role(): null when no JWT is set.
-- Never run against the live project.
\set ON_ERROR_STOP 1

\ir session_low_live_schema.sql
create table if not exists public.platform_settings (id text primary key, data jsonb);
insert into public.platform_settings (id, data) values ('global', '{}'::jsonb) on conflict do nothing;

create or replace function auth.role() returns text
language sql stable as $$
  select nullif(current_setting('request.jwt.claim.role', true), '');
$$;

create or replace function public.current_user_role() returns text
language sql stable as $$
  select role from public.profiles where id = auth.uid();
$$;

\ir ../migrations/20261230190000_package_entry_session_count.sql

insert into public.profiles (id, role, name) values
  ('00000000-0000-0000-0000-0000000000ee', 'owner', 'Owner'),
  ('00000000-0000-0000-0000-0000000000c1', 'client', 'Single Package'),
  ('00000000-0000-0000-0000-0000000000c2', 'client', 'Membership'),
  ('00000000-0000-0000-0000-0000000000c3', 'client', 'Rebuy');

insert into public.membership_plans (id, data) values
  ('pkg', '{"kind":"package","name":"8 Pack","maxSessions":8}'),
  ('mem', '{"kind":"membership","name":"Monthly","maxSessions":8}');

insert into public.clients (profile_id, membership_plan_id, plans) values
  ('00000000-0000-0000-0000-0000000000c1', 'pkg',
    '[{"planId":"pkg","status":"active","startDate":"2026-12-01","entryId":"one","primary":true,"maxSessionsOverride":8}]'),
  ('00000000-0000-0000-0000-0000000000c2', 'mem',
    '[{"planId":"mem","status":"active","startDate":"2026-12-01","entryId":"month","primary":true,"maxSessionsOverride":8,"maxSessionsOverrideMonth":"2026-12"}]'),
  ('00000000-0000-0000-0000-0000000000c3', 'pkg',
    '[{"planId":"pkg","status":"ended","startDate":"2026-10-01","entryId":"old"},
      {"planId":"pkg","status":"active","startDate":"2026-12-01","entryId":"new","primary":true,"maxSessionsOverride":8}]');

grant usage on schema public, auth to authenticated;
grant select, update on public.clients to authenticated;
grant select on public.profiles, public.membership_plans to authenticated;
grant execute on function auth.uid() to authenticated;
grant execute on function auth.role() to authenticated;
grant execute on function public.set_entry_sessions_remaining(uuid, text, integer) to authenticated;

-- Installed owner app: authenticated, JWT role authenticated.
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ee', false);
select set_config('test.role', 'owner', false);

update public.clients
   set plans = '[{"planId":"pkg","status":"active","startDate":"2026-12-01","entryId":"one","primary":true,"maxSessionsOverride":10}]'
 where profile_id = '00000000-0000-0000-0000-0000000000c1';

update public.clients
   set plans = '[{"planId":"mem","status":"active","startDate":"2026-12-01","entryId":"month","primary":true,"maxSessionsOverride":12,"maxSessionsOverrideMonth":"2026-12"}]'
 where profile_id = '00000000-0000-0000-0000-0000000000c2';

do $$
begin
  begin
    update public.clients
       set plans = '[{"planId":"pkg","status":"ended","startDate":"2026-10-01","entryId":"old"},
                     {"planId":"pkg","status":"active","startDate":"2026-12-01","entryId":"new","primary":true,"maxSessionsOverride":16}]'
     where profile_id = '00000000-0000-0000-0000-0000000000c3';
    raise exception 'rebought package save should have failed';
  exception when others then
    if sqlerrm not like '%rebought package%' then
      raise;
    end if;
  end;
end $$;

select public.set_entry_sessions_remaining('00000000-0000-0000-0000-0000000000c3', 'new', 6);
reset role;

do $$
begin
  if (select plans->0->>'maxSessionsOverride' from public.clients where profile_id = '00000000-0000-0000-0000-0000000000c1') <> '10' then
    raise exception 'owner app save on a single package did not stick';
  end if;
  if (select plans->0->>'maxSessionsOverride' from public.clients where profile_id = '00000000-0000-0000-0000-0000000000c2') <> '12' then
    raise exception 'owner app save on a membership did not stick';
  end if;
  if (select plans->1->>'maxSessionsOverride' from public.clients where profile_id = '00000000-0000-0000-0000-0000000000c3') <> '6' then
    raise exception 'package RPC did not save remaining sessions';
  end if;
end $$;

-- SQL owner: no JWT, auth.role() is null.
select set_config('request.jwt.claim.role', '', false);
select set_config('request.jwt.claim.sub', '', false);
update public.clients
   set plans = jsonb_set(plans, '{0,maxSessionsOverride}', '15')
 where profile_id = '00000000-0000-0000-0000-0000000000c1';
do $$
begin
  if (select plans->0->>'maxSessionsOverride' from public.clients where profile_id = '00000000-0000-0000-0000-0000000000c1') <> '15' then
    raise exception 'SQL owner override did not stick';
  end if;
end $$;

-- Dismiss updates the notice stored under the purchase key.
insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body)
values ('00000000-0000-0000-0000-0000000000c1', 'package_discount', 'pkg', '2026-12-01', 'one', 'Renew', 'discount');
set role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c1', false);
select public.dismiss_package_renewal('pkg', '2026-12-01', 'package_discount');
reset role;
do $$
begin
  if (select count(*) from public.client_notices where client_id = '00000000-0000-0000-0000-0000000000c1' and kind = 'package_discount') <> 1 then
    raise exception 'dismiss created a second notice';
  end if;
  if not exists (
    select 1 from public.client_notices
    where client_id = '00000000-0000-0000-0000-0000000000c1'
      and entry_key = 'one' and dismissed_at is not null and forfeited
  ) then
    raise exception 'dismiss did not forfeit the purchase notice';
  end if;
end $$;

-- Shared helpers exist after the first migration only.
do $$
begin
  if to_regprocedure('public.session_entry_counts(uuid)') is null then
    raise exception 'session_entry_counts missing after counting migration';
  end if;
  if to_regprocedure('public.client_has_other_sessions(uuid,text)') is null then
    raise exception 'client_has_other_sessions missing after counting migration';
  end if;
end $$;

-- Legacy key follows the purchase when an earlier entry is removed.
insert into public.profiles (id, role, name) values
  ('00000000-0000-0000-0000-0000000000c4', 'client', 'Legacy');
insert into public.clients (profile_id, membership_plan_id, plans) values
  ('00000000-0000-0000-0000-0000000000c4', 'pkg',
    '[{"planId":"pkg","status":"ended","startDate":"2026-09-01"},
      {"planId":"pkg","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8}]');

insert into public.bookings (id, client_id, date, slot_min, plan_id, attendance_status)
values ('30000000-0000-0000-0000-0000000000c4', '00000000-0000-0000-0000-0000000000c4', '2026-12-10', 600, 'pkg', 'checked-in');

update public.clients
   set plans = '[{"planId":"pkg","status":"active","startDate":"2026-12-01","primary":true,"maxSessionsOverride":8}]'
 where profile_id = '00000000-0000-0000-0000-0000000000c4';

do $$
begin
  if public.sessions_consumed('00000000-0000-0000-0000-0000000000c4', 'pkg') <> 1 then
    raise exception 'legacy assignment was lost after the earlier entry was removed';
  end if;
end $$;

select 'owner role checks passed' as result;
