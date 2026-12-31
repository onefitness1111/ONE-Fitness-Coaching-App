-- Fails if any watch function grant is outside the allowlist.
\set ON_ERROR_STOP on

do $$
declare
  rec record;
  allowed text[] := array[
    'watch_sync_capability:authenticated',
    'watch_sync_capability:service_role',
    'watch_start_attempt:authenticated',
    'watch_start_attempt:service_role',
    'watch_open_attempt:authenticated',
    'watch_open_attempt:service_role',
    'watch_upsert_own_set:authenticated',
    'watch_upsert_own_set:service_role',
    'watch_upsert_coach_set:authenticated',
    'watch_upsert_coach_set:service_role',
    'watch_end_attempt:authenticated',
    'watch_end_attempt:service_role',
    'watch_append_own_log:authenticated',
    'watch_append_own_log:service_role',
    'append_watch_workout_log:authenticated',
    'append_watch_workout_log:service_role',
    'watch_set_workout_comment:authenticated',
    'watch_set_workout_comment:service_role',
    'watch_close_other_days:authenticated',
    'watch_close_other_days:service_role',
    'watch_booking_counts:authenticated',
    'watch_booking_counts:service_role',
    'watch_parse_ts:authenticated',
    'watch_parse_ts:service_role',
    'watch_parse_date:authenticated',
    'watch_parse_date:service_role'
  ];
  key text;
begin
  for rec in
    select p.proname, r.rolname
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      join pg_roles r on r.rolname in ('anon', 'authenticated')
     where n.nspname = 'public'
       and (p.proname like 'watch_%' or p.proname in ('append_watch_workout_log'))
       and has_function_privilege(r.rolname, p.oid, 'EXECUTE')
  loop
    key := rec.proname || ':' || rec.rolname;
    if not key = any(allowed) then
      raise exception 'grant outside allowlist: %', key;
    end if;
  end loop;
  if has_function_privilege('anon', 'public.watch_sync_capability()', 'EXECUTE') then
    raise exception 'anon can execute watch_sync_capability';
  end if;
  if has_table_privilege('anon', 'public.watch_attempts', 'SELECT')
     or has_table_privilege('anon', 'public.watch_live_sets', 'SELECT') then
    raise exception 'anon can select watch tables';
  end if;
  if has_table_privilege('authenticated', 'public.watch_live_sets', 'INSERT')
     or has_table_privilege('authenticated', 'public.watch_attempts', 'UPDATE') then
    raise exception 'authenticated can write watch tables directly';
  end if;
end $$;

select 'grant allowlist passed' as result;
