-- Round 4 checks for the independent audit of b842329.
-- Run only against a local database that already applied the fixture and apply.sql.
\set ON_ERROR_STOP on

do $$
declare
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  c2 uuid := '22222222-2222-2222-2222-222222222222';
  coach_a uuid := '33333333-3333-3333-3333-333333333333';
  coach_b uuid := '44444444-4444-4444-4444-444444444444';
  owner_id uuid := '55555555-5555-5555-5555-555555555555';
  zone text := public.watch_business_timezone();
  local_now timestamp := now() at time zone zone;
  today date := local_now::date;
  cur_slot int := greatest(0, floor(extract(epoch from local_now::time) / 60)::int - 10);
  res_bool boolean;
  saved jsonb;
  status_val text;
  ended timestamptz;
  blocked boolean;
begin
  insert into public.profiles(id, role) values
    (c1, 'client'), (c2, 'client'), (coach_a, 'coach'), (coach_b, 'coach'), (owner_id, 'owner')
  on conflict do nothing;
  insert into public.clients(profile_id) values (c1), (c2) on conflict do nothing;
  insert into public.client_records(profile_id, data) values (c1, '{}'::jsonb), (c2, '{}'::jsonb)
  on conflict do nothing;
  delete from public.watch_live_sets where client_id in (c1, c2);
  delete from public.watch_attempt_runs where client_id in (c1, c2);
  delete from public.watch_attempts where client_id in (c1, c2);
  delete from public.live_set_logs where client_id in (c1, c2);
  delete from public.live_day_runs where client_id in (c1, c2);
  delete from public.bookings where client_id in (c1, c2);
  delete from public.session_runs where trainer_id in (coach_a, coach_b);

  if has_function_privilege('authenticated', 'public.watch_session_active(uuid, date, text)', 'EXECUTE') then
    raise exception 'watch_session_active is still executable by authenticated';
  end if;
  if has_function_privilege('authenticated', 'public.watch_attempt_known(text)', 'EXECUTE') then
    raise exception 'watch_attempt_known is still executable by authenticated';
  end if;
  if has_function_privilege('authenticated', 'public.upsert_watch_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean)', 'EXECUTE') then
    raise exception 'upsert_watch_live_set is still executable by authenticated';
  end if;
  if not has_function_privilege('authenticated', 'public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean)', 'EXECUTE') then
    raise exception 'client own-set RPC is not executable';
  end if;
  if not has_function_privilege('authenticated', 'public.watch_upsert_coach_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean)', 'EXECUTE') then
    raise exception 'coach set RPC is not executable';
  end if;

  -- Hijack: ended booking coach must not own the walk-in coach's live run.
  insert into public.bookings(client_id, trainer_id, date, slot_min, duration_min, cancelled_at, attendance_status)
  values (c1, coach_a, today, cur_slot, 60, null, null);
  insert into public.session_runs(trainer_id, date, slot_min, duration_min, started_at, ended_at)
  values (coach_a, today, cur_slot, 60, now() - interval '20 minutes', now() - interval '5 minutes');

  perform set_config('request.jwt.claims', json_build_object('sub', coach_b, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.start_live_day(c1, today, 'day-hijack', 'prog1', 'coach', coach_b);
  res_bool := public.watch_coach_authorized(c1, today, 'day-hijack');
  execute 'RESET ROLE';
  if not res_bool then
    raise exception 'walk-in coach lost authorization after the booked coach ended';
  end if;

  perform set_config('request.jwt.claims', json_build_object('sub', coach_a, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  res_bool := public.watch_coach_authorized(c1, today, 'day-hijack');
  execute 'RESET ROLE';
  if res_bool then
    raise exception 'ended booking coach hijacked the walk-in session';
  end if;

  delete from public.live_day_runs where client_id = c1;
  delete from public.live_set_logs where client_id = c1;
  delete from public.session_runs where trainer_id = coach_a;
  delete from public.bookings where client_id = c1;

  -- Unrelated coach cannot kill a watch-tied live run.
  perform set_config('request.jwt.claims', json_build_object('sub', coach_a, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.start_live_day(c1, today, 'day-kill', 'prog1', 'coach', coach_a);
  execute 'RESET ROLE';

  perform set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.watch_upsert_own_set(today, 'day-kill', 'prog1', 'Bench', 1, 'reps', 8, now(), 'att-kill', null, false);
  execute 'RESET ROLE';

  perform set_config('request.jwt.claims', json_build_object('sub', coach_b, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.end_live_logs(c1, today, 'day-kill');
  execute 'RESET ROLE';

  perform set_config('request.jwt.claims', json_build_object('sub', coach_a, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  res_bool := public.watch_coach_authorized(c1, today, 'day-kill');
  execute 'RESET ROLE';
  if not res_bool then
    raise exception 'unrelated coach ended another coach''s watch-tied live run';
  end if;

  -- Ordinary phone-only end still works for a coach who works with the client.
  perform set_config('request.jwt.claims', json_build_object('sub', coach_b, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.start_live_day(c1, today, 'day-phone', 'prog1', 'coach', coach_b);
  perform public.end_live_logs(c1, today, 'day-phone');
  execute 'RESET ROLE';
  select ended_at into ended from public.live_day_runs
   where client_id = c1 and day_id = 'day-phone' order by started_at desc limit 1;
  if ended is null then
    raise exception 'phone-only end_live_logs no longer ends the live run';
  end if;

  -- Unrelated coach cannot read or overwrite a finished private watch log.
  perform set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.watch_upsert_own_set(today, 'day-solo-priv', 'prog1', 'Squat', 1, 'reps', 12, now(), 'att-solo-priv', null, false);
  perform public.watch_append_own_log(jsonb_build_object(
    'id', 'att-solo-priv', 'date', today::text, 'dayId', 'day-solo-priv', 'programId', 'prog1',
    'watchShared', true, 'exercises', jsonb_build_array(jsonb_build_object('name', 'Squat', 'sets', jsonb_build_array(jsonb_build_object('setNum', 1, 'completedReps', 12))))
  ));
  execute 'RESET ROLE';

  blocked := false;
  begin
    perform set_config('request.jwt.claims', json_build_object('sub', coach_b, 'role', 'authenticated')::text, true);
    execute 'SET LOCAL ROLE authenticated';
    saved := public.append_watch_workout_log(c1, jsonb_build_object(
      'id', 'att-solo-priv', 'date', today::text, 'dayId', 'day-solo-priv', 'programId', 'prog1',
      'watchShared', true, 'exercises', '[]'::jsonb
    ));
    execute 'RESET ROLE';
  exception when others then
    blocked := true;
    execute 'RESET ROLE';
  end;
  if not blocked then
    raise exception 'unrelated coach overwrote a private watch log: %', saved;
  end if;

  blocked := false;
  begin
    perform set_config('request.jwt.claims', json_build_object('sub', coach_b, 'role', 'authenticated')::text, true);
    execute 'SET LOCAL ROLE authenticated';
    perform public.append_workout_log(c1, jsonb_build_object(
      'id', 'att-solo-priv', 'date', today::text, 'dayId', 'day-solo-priv', 'programId', 'prog1',
      'exercises', '[]'::jsonb
    ));
    execute 'RESET ROLE';
  exception when others then
    blocked := true;
    execute 'RESET ROLE';
  end;
  if not blocked then
    raise exception 'unrelated coach overwrote a private watch log through append_workout_log';
  end if;

  -- Delayed finish: client finishes first, session coach ends the run, then finishes the log.
  perform set_config('request.jwt.claims', json_build_object('sub', coach_a, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.start_live_day(c1, today, 'day-delay', 'prog1', 'coach', coach_a);
  execute 'RESET ROLE';

  perform set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.watch_upsert_own_set(today, 'day-delay', 'prog1', 'Bench', 1, 'reps', 9, now(), 'att-delay', null, false);
  perform public.watch_append_own_log(jsonb_build_object(
    'id', 'att-delay', 'date', today::text, 'dayId', 'day-delay', 'programId', 'prog1',
    'watchShared', true, 'exercises', jsonb_build_array(jsonb_build_object('name', 'Bench', 'sets', jsonb_build_array(jsonb_build_object('setNum', 1, 'completedReps', 9, 'setLoggedAt', now()::text))))
  ));
  execute 'RESET ROLE';

  perform set_config('request.jwt.claims', json_build_object('sub', coach_a, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.end_live_logs(c1, today, 'day-delay');
  saved := public.append_watch_workout_log(c1, jsonb_build_object(
    'id', 'att-delay', 'date', today::text, 'dayId', 'day-delay', 'programId', 'prog1',
    'watchShared', true, 'exercises', jsonb_build_array(jsonb_build_object('name', 'Bench', 'sets', jsonb_build_array(jsonb_build_object('setNum', 1, 'completedReps', 9, 'completedWeight', 135, 'setLoggedAt', now()::text, 'weightAt', now()::text))))
  ));
  execute 'RESET ROLE';
  if saved is null then
    raise exception 'session coach could not finish after the client finished first';
  end if;

  -- Authorized coach end still closes the shared attempt.
  perform set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.watch_upsert_own_set(today, 'day-end', 'prog1', 'Bench', 1, 'reps', 10, now(), 'att-end-test', null, false);
  execute 'RESET ROLE';
  perform set_config('request.jwt.claims', json_build_object('sub', coach_a, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.start_live_day(c1, today, 'day-end', 'prog1', 'coach', coach_a);
  perform public.end_live_logs(c1, today, 'day-end');
  execute 'RESET ROLE';
  select status into status_val from public.watch_attempts where attempt_id = 'att-end-test';
  if status_val is distinct from 'finished' then
    raise exception 'authorized coach end did not finish the watch attempt';
  end if;

  if public.watch_coach_start_unlocks_sets() is not true then
    raise exception 'owner decision watch_coach_start_unlocks_sets is not true';
  end if;

  -- P2-B: Coach A's ended live run must not lock Coach B's later booking.
  delete from public.live_day_runs where client_id = c1;
  delete from public.bookings where client_id = c1;
  delete from public.session_runs where trainer_id in (coach_a, coach_b);
  insert into public.bookings(client_id, trainer_id, date, slot_min, duration_min)
  values (c1, coach_a, today, greatest(0, cur_slot - 60), 60),
         (c1, coach_b, today, cur_slot + 10, 60);
  insert into public.live_day_runs(client_id, log_date, day_id, program_id, started_by, started_role, trainer_id, started_at, ended_at)
  values (c1, today, 'day-p2b', 'prog1', coach_a, 'coach', coach_a, now() - interval '60 minutes', now() - interval '2 minutes');
  if public.watch_session_coach(c1, today, 'day-p2b') is distinct from coach_b then
    raise exception 'P2-B ended coach A run locked out coach B booking';
  end if;

  -- P2-C: a later private solo attempt is not covered by a stale morning run.
  delete from public.live_day_runs where client_id = c1;
  delete from public.bookings where client_id = c1;
  delete from public.watch_attempts where client_id = c1;
  delete from public.watch_live_sets where client_id = c1;
  insert into public.live_day_runs(client_id, log_date, day_id, program_id, started_by, started_role, trainer_id, started_at, ended_at)
  values (c1, today, 'day-p2c', 'prog1', coach_a, 'coach', coach_a, now() - interval '5 hours', now() - interval '4 hours');
  perform set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.watch_upsert_own_set(today, 'day-p2c', 'prog1', 'Curl', 1, 'reps', 12, now(), 'att-p2c-solo', null, false);
  perform public.watch_append_own_log(jsonb_build_object(
    'id', 'att-p2c-solo', 'date', today::text, 'dayId', 'day-p2c', 'programId', 'prog1',
    'watchShared', true, 'exercises', jsonb_build_array(jsonb_build_object('name', 'Curl', 'sets', jsonb_build_array(jsonb_build_object('setNum', 1, 'completedReps', 12))))
  ));
  execute 'RESET ROLE';
  blocked := false;
  begin
    perform set_config('request.jwt.claims', json_build_object('sub', coach_a, 'role', 'authenticated')::text, true);
    execute 'SET LOCAL ROLE authenticated';
    perform public.append_watch_workout_log(c1, jsonb_build_object(
      'id', 'att-p2c-solo', 'date', today::text, 'dayId', 'day-p2c', 'programId', 'prog1',
      'watchShared', true, 'exercises', '[]'::jsonb
    ));
    execute 'RESET ROLE';
  exception when others then
    blocked := true;
    execute 'RESET ROLE';
  end;
  if not blocked then
    raise exception 'P2-C stale morning coach finished a later private solo attempt';
  end if;

  -- Legitimate delayed finish still works for the coach who ran that session.
  perform set_config('request.jwt.claims', json_build_object('sub', coach_a, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.start_live_day(c1, today, 'day-p2c-ok', 'prog1', 'coach', coach_a);
  execute 'RESET ROLE';
  perform set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.watch_upsert_own_set(today, 'day-p2c-ok', 'prog1', 'Bench', 1, 'reps', 9, now(), 'att-p2c-ok', null, false);
  perform public.watch_append_own_log(jsonb_build_object(
    'id', 'att-p2c-ok', 'date', today::text, 'dayId', 'day-p2c-ok', 'programId', 'prog1',
    'watchShared', true, 'exercises', jsonb_build_array(jsonb_build_object('name', 'Bench', 'sets', jsonb_build_array(jsonb_build_object('setNum', 1, 'completedReps', 9, 'setLoggedAt', now()::text))))
  ));
  execute 'RESET ROLE';
  perform set_config('request.jwt.claims', json_build_object('sub', coach_a, 'role', 'authenticated')::text, true);
  execute 'SET LOCAL ROLE authenticated';
  perform public.end_live_logs(c1, today, 'day-p2c-ok');
  saved := public.append_watch_workout_log(c1, jsonb_build_object(
    'id', 'att-p2c-ok', 'date', today::text, 'dayId', 'day-p2c-ok', 'programId', 'prog1',
    'watchShared', true, 'exercises', jsonb_build_array(jsonb_build_object('name', 'Bench', 'sets', jsonb_build_array(jsonb_build_object('setNum', 1, 'completedReps', 9, 'completedWeight', 135, 'setLoggedAt', now()::text, 'weightAt', now()::text))))
  ));
  execute 'RESET ROLE';
  if saved is null then
    raise exception 'P2-C legitimate session coach could not delayed-finish';
  end if;
end $$;

select 'round4 suite passed' as result;
