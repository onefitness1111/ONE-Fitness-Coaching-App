-- Locked plan saves compare the JSON the server stored, then save again.
-- Never run against the live project.
\set ON_ERROR_STOP 1

\ir session_low_live_schema.sql
\ir ../migrations/20261230190000_package_entry_session_count.sql
\ir ../migrations/20261230194500_primary_follows_sessions.sql

update public.session_feature_flags set primary_switch_enabled = true;

insert into public.profiles (id, role, name) values
  ('40000000-0000-0000-0000-000000000001', 'owner', 'Owner'),
  ('40000000-0000-0000-0000-000000000002', 'client', 'Snapshot');
insert into public.membership_plans (id, data) values
  ('mem', '{"kind":"membership","name":"Membership","maxSessions":4}'),
  ('pack', '{"kind":"package","name":"8 Pack","maxSessions":8}');

insert into public.clients (profile_id, membership_plan_id, plans) values (
  '40000000-0000-0000-0000-000000000002',
  'mem',
  '[{"planId":"mem","status":"active","startDate":"2026-11-01","entryId":"mem-1","primary":false,"termMonths":null,"rolloverSessions":0,"endedAt":"2026-10-01","expiredAt":"2026-10-02"},
    {"planId":"pack","status":"active","startDate":"2026-12-01","entryId":"pack-1","primary":true,"termMonths":null,"rolloverSessions":0}]'
);

select set_config('request.jwt.claim.sub', '40000000-0000-0000-0000-000000000001', false);
select set_config('request.jwt.claim.role', 'service_role', false);
select set_config('test.role', 'owner', false);

-- First save uses the stored document, including null, false, and zero.
do $$
declare
  expected jsonb;
  stored jsonb;
begin
  select plans into expected from public.clients where profile_id = '40000000-0000-0000-0000-000000000002';
  perform public.replace_client_plans_locked(
    '40000000-0000-0000-0000-000000000002',
    expected,
    jsonb_set(expected, '{1,endsAt}', '"2027-01-15"'),
    null
  );
  select plans into stored from public.clients where profile_id = '40000000-0000-0000-0000-000000000002';
  if stored -> 1 ->> 'endsAt' is distinct from '2027-01-15' then
    raise exception 'first save did not store the end date';
  end if;
  -- The primary-switch trigger drops a false primary flag. The other
  -- stored keys, including null and zero, stay on the row.
  if stored -> 0 -> 'termMonths' is distinct from 'null'::jsonb
     or stored -> 0 ->> 'rolloverSessions' is distinct from '0'
     or stored -> 0 ? 'primary'
     or stored -> 0 ->> 'endedAt' is distinct from '2026-10-01'
     or stored -> 0 ->> 'expiredAt' is distinct from '2026-10-02' then
    raise exception 'first save dropped stored keys: %', stored;
  end if;
end $$;

-- Second save starts from what the first save left in the row, and adds a purchase.
do $$
declare
  expected jsonb;
  stored jsonb;
begin
  select plans into expected from public.clients where profile_id = '40000000-0000-0000-0000-000000000002';
  perform public.replace_client_plans_locked(
    '40000000-0000-0000-0000-000000000002',
    expected,
    expected || '[{"planId":"pack","status":"active","startDate":"2026-12-30","entryId":"pack-2"}]'::jsonb,
    null
  );
  select plans into stored from public.clients where profile_id = '40000000-0000-0000-0000-000000000002';
  if jsonb_array_length(stored) <> 3 or stored -> 2 ->> 'entryId' is distinct from 'pack-2' then
    raise exception 'second save did not keep the new purchase: %', stored;
  end if;
end $$;

-- A stale snapshot is rejected. Retrying with the current row succeeds.
do $$
declare
  stale jsonb;
  current_plans jsonb;
begin
  select plans into stale from public.clients where profile_id = '40000000-0000-0000-0000-000000000002';
  update public.clients
     set plans = jsonb_set(plans, '{1,priceCents}', '1200')
   where profile_id = '40000000-0000-0000-0000-000000000002';
  begin
    perform public.replace_client_plans_locked(
      '40000000-0000-0000-0000-000000000002',
      stale,
      stale,
      null
    );
    raise exception 'stale snapshot was accepted';
  exception
    when others then
      if sqlerrm = 'stale snapshot was accepted' then
        raise;
      end if;
      if sqlerrm not like '%Plans changed%' then
        raise exception 'unexpected conflict error: %', sqlerrm;
      end if;
  end;
  select plans into current_plans from public.clients where profile_id = '40000000-0000-0000-0000-000000000002';
  perform public.replace_client_plans_locked(
    '40000000-0000-0000-0000-000000000002',
    current_plans,
    jsonb_set(current_plans, '{2,endsAt}', '"2027-02-01"'),
    null
  );
  if (select plans -> 2 ->> 'endsAt' from public.clients where profile_id = '40000000-0000-0000-0000-000000000002')
     is distinct from '2027-02-01' then
    raise exception 'retry after conflict did not save';
  end if;
end $$;

select 'plan save snapshot checks passed' as result;
