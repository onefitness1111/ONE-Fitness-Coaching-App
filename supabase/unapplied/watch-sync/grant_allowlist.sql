-- Fails if any watch function or table grant is outside the allowlist.
\set ON_ERROR_STOP on

do $$
declare
  rec record;
  allowed text[] := array[
    'watch_sync_capability:authenticated',
    'watch_sync_capability:service_role',
    'watch_upsert_own_set:authenticated',
    'watch_upsert_own_set:service_role',
    'watch_append_own_log:authenticated',
    'watch_append_own_log:service_role',
    'watch_open_attempt:authenticated',
    'watch_open_attempt:service_role',
    'append_watch_workout_log:authenticated',
    'append_watch_workout_log:service_role',
    'watch_upsert_coach_set:authenticated',
    'watch_upsert_coach_set:service_role',
    'watch_coach_authorized:authenticated',
    'watch_coach_authorized:service_role'
  ];
  key text;
begin
  for rec in
    select p.proname, r.rolname
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      join pg_roles r on r.rolname in ('anon', 'authenticated')
     where n.nspname = 'public'
       and (p.proname like 'watch_%' or p.proname in ('append_watch_workout_log', 'upsert_watch_live_set', 'merge_workout_set', 'merge_workout_log'))
       and has_function_privilege(r.rolname, p.oid, 'EXECUTE')
  loop
    key := rec.proname || ':' || rec.rolname;
    if not key = any(allowed) then
      raise exception 'grant outside allowlist: %', key;
    end if;
  end loop;
  if has_function_privilege('anon', 'public.watch_parse_date(text)', 'EXECUTE') then
    raise exception 'anon can execute watch_parse_date';
  end if;
  if has_function_privilege('authenticated', 'public.watch_session_active(uuid, date, text)', 'EXECUTE') then
    raise exception 'authenticated can execute watch_session_active';
  end if;
  if has_function_privilege('authenticated', 'public.watch_attempt_known(text)', 'EXECUTE') then
    raise exception 'authenticated can execute watch_attempt_known';
  end if;
  if has_function_privilege('authenticated', 'public.upsert_watch_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean)', 'EXECUTE') then
    raise exception 'authenticated can execute upsert_watch_live_set';
  end if;
end $$;

select 'grant allowlist passed' as result;
