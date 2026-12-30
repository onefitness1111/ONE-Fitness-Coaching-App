-- Round 3 authorization, grant, attempt, rollback, and merge checks.
-- Run only against a local database that already applied the fixture and apply.sql.
\set ON_ERROR_STOP on

do $$
declare
  client_a uuid := '11111111-1111-1111-1111-111111111111';
  client_b uuid := '22222222-2222-2222-2222-222222222222';
  coach_a uuid := '33333333-3333-3333-3333-333333333333';
  coach_b uuid := '44444444-4444-4444-4444-444444444444';
  owner_id uuid := '55555555-5555-5555-5555-555555555555';
  blocked boolean;
  seen int;
  attempt text;
  merged jsonb;
begin
  insert into public.profiles(id, role) values
    (client_a, 'client'), (client_b, 'client'),
    (coach_a, 'coach'), (coach_b, 'coach'),
    (owner_id, 'owner')
  on conflict do nothing;
  insert into public.clients(profile_id) values (client_a), (client_b)
  on conflict do nothing;
  insert into public.client_records(profile_id, data) values
    (client_a, '{}'::jsonb), (client_b, '{}'::jsonb)
  on conflict do nothing;

  -- Production-equivalent default privileges: a fresh function is executable
  -- by authenticated until the migration revokes it.
  execute 'create or replace function public.watch_round3_default_probe() returns int language sql as $f$ select 1 $f$';
  if not has_function_privilege('authenticated', 'public.watch_round3_default_probe()', 'EXECUTE') then
    raise exception 'fixture does not reproduce production default EXECUTE for authenticated';
  end if;
  if not has_function_privilege('anon', 'public.watch_round3_default_probe()', 'EXECUTE') then
    raise exception 'fixture does not reproduce production default EXECUTE for anon';
  end if;
  execute 'drop function public.watch_round3_default_probe()';

  perform set_config('request.jwt.claims', json_build_object('sub', client_a, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', client_a::text, true);
  execute 'set local role authenticated';
  perform public.watch_upsert_own_set(current_date, 'solo', 'prog', 'Bench', 1, 'reps', 8, now(), 'attempt-solo', null, false);
  execute 'reset role';

  -- Anonymous callers cannot execute watch RPCs.
  if has_function_privilege('anon', 'public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean)', 'EXECUTE') then
    raise exception 'anon can execute watch_upsert_own_set';
  end if;
  if has_function_privilege('authenticated', 'public.watch_publish_attempt(text)', 'EXECUTE') then
    raise exception 'authenticated can execute watch_publish_attempt';
  end if;
  if has_function_privilege('authenticated', 'public.watch_match_attempt(uuid, date, text, boolean, text)', 'EXECUTE') then
    raise exception 'authenticated can execute watch_match_attempt';
  end if;

  -- Another client cannot open or read the solo attempt.
  perform set_config('request.jwt.claims', json_build_object('sub', client_b, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', client_b::text, true);
  execute 'set local role authenticated';
  blocked := false;
  begin
    perform public.watch_open_attempt(client_a, current_date, 'solo');
  exception when others then
    blocked := true;
  end;
  if not blocked then
    raise exception 'other client opened a solo watch attempt';
  end if;
  select count(*) into seen from public.watch_live_sets where attempt_id = 'attempt-solo';
  if seen <> 0 then
    raise exception 'other client read solo watch sets';
  end if;
  execute 'reset role';

  -- An unrelated coach cannot read or close the solo attempt.
  perform set_config('request.jwt.claims', json_build_object('sub', coach_b, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', coach_b::text, true);
  execute 'set local role authenticated';
  attempt := public.watch_open_attempt(client_a, current_date, 'solo');
  if attempt is not null then
    raise exception 'unrelated coach saw a solo watch attempt';
  end if;
  perform public.end_live_logs(client_a, current_date, 'solo');
  if exists (select 1 from public.watch_attempts where attempt_id = 'attempt-solo' and status = 'finished') then
    raise exception 'unrelated coach closed a private solo watch workout';
  end if;
  execute 'reset role';

  -- Owner can read watch rows.
  perform set_config('request.jwt.claims', json_build_object('sub', owner_id, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', owner_id::text, true);
  execute 'set local role authenticated';
  select count(*) into seen from public.watch_live_sets where attempt_id = 'attempt-solo';
  if seen < 1 then
    raise exception 'owner could not read watch rows';
  end if;
  execute 'reset role';

  -- Two same-day attempts stay distinct.
  perform set_config('request.jwt.claims', json_build_object('sub', client_a, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', client_a::text, true);
  execute 'set local role authenticated';
  perform public.watch_upsert_own_set(current_date, 'solo', 'prog', 'Bench', 1, 'reps', 6, now(), 'attempt-second', null, false);
  if (select count(distinct attempt_id) from public.watch_live_sets where day_id = 'solo') < 2 then
    raise exception 'second same-day workout reused the first attempt';
  end if;

  -- A different finish id does not merge into the open attempt.
  perform public.append_workout_log(client_a, jsonb_build_object(
    'id', 'phone-other',
    'date', current_date::text,
    'dayId', 'solo',
    'programId', 'prog',
    'programName', 'P',
    'dayTitle', 'Solo',
    'exercises', '[]'::jsonb
  ));
  if exists (
    select 1 from public.client_records cr,
      jsonb_array_elements(cr.data->'workoutLogs') l
     where cr.profile_id = client_a and l->>'id' = 'attempt-solo'
  ) then
    raise exception 'a new phone id was rewritten onto the watch attempt';
  end if;
  execute 'reset role';

  merged := public.merge_workout_set(
    '{"setNum":1,"completedReps":8,"repsAt":"2026-12-30T12:00:00Z","setLoggedAt":"2026-12-30T12:00:00Z"}'::jsonb,
    '{"setNum":1,"clearedFields":["completedReps"],"repsAt":"2026-12-30T12:05:00Z","setLoggedAt":"2026-12-30T12:05:00Z"}'::jsonb
  );
  if merged->>'completedReps' is not null then
    raise exception 'newer clear did not win';
  end if;
end $$;

select 'round3 suite passed' as result;
