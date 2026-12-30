
\set ON_ERROR_STOP on
CREATE TEMP TABLE test_results (
  id serial primary key,
  name text not null,
  status text not null,
  detail text not null
);

-- Seed users: client1, client2, coach1, owner1
INSERT INTO public.profiles(id, role) VALUES
  ('11111111-1111-1111-1111-111111111111', 'client'),
  ('22222222-2222-2222-2222-222222222222', 'client'),
  ('33333333-3333-3333-3333-333333333333', 'coach'),
  ('44444444-4444-4444-4444-444444444444', 'owner')
ON CONFLICT DO NOTHING;
INSERT INTO public.clients(profile_id) VALUES
  ('11111111-1111-1111-1111-111111111111'),
  ('22222222-2222-2222-2222-222222222222')
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION pg_temp.as_user(u uuid, r text default 'authenticated') RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', coalesce(u::text, ''), 'role', r)::text, false);
  PERFORM set_config('request.jwt.claim.sub', coalesce(u::text, ''), false);
  PERFORM set_config('request.jwt.claim.role', r, false);
  IF r = 'anon' THEN
    EXECUTE 'SET LOCAL ROLE anon';
  ELSE
    EXECUTE 'SET LOCAL ROLE authenticated';
  END IF;
END $$;

-- ============================================================================
-- N1: Real Phone JSON (per-field stamps, explicit clears only) preserves Watch orthogonal fields
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  saved jsonb;
  s1 jsonb;
  s2 jsonb;
BEGIN
  PERFORM pg_temp.as_user(c1);
  -- Watch saves Set 1 (reps=10, time="0:45") and Set 2 (reps=12, weight=135)
  PERFORM public.watch_append_own_log(jsonb_build_object(
    'id', 'att-n1', 'date', '2026-12-30', 'dayId', 'day-n1', 'watchShared', true,
    'exercises', jsonb_build_array(jsonb_build_object(
      'name', 'Bench', 'sets', jsonb_build_array(
        jsonb_build_object('setNum', 1, 'completedReps', 10, 'repsAt', '2026-12-30T10:00:10Z',
                           'completedTime', '0:45', 'timeAt', '2026-12-30T10:00:10Z',
                           'setLoggedAt', '2026-12-30T10:00:10Z', 'completed', true),
        jsonb_build_object('setNum', 2, 'completedReps', 12, 'repsAt', '2026-12-30T10:01:00Z',
                           'completedWeight', 135, 'weightAt', '2026-12-30T10:01:00Z',
                           'setLoggedAt', '2026-12-30T10:01:00Z', 'completed', true)
      )
    ))
  ));

  -- Phone enters ONLY weight=135 on Set 1 (untouched reps/time are null, clearedFields=[])
  -- and explicitly clears reps on Set 2 (clearedFields=["completedReps"], repsAt=10:02:00Z)
  saved := public.append_watch_workout_log(c1, jsonb_build_object(
    'id', 'att-n1', 'date', '2026-12-30', 'dayId', 'day-n1', 'watchShared', true,
    'exercises', jsonb_build_array(jsonb_build_object(
      'name', 'Bench', 'sets', jsonb_build_array(
        jsonb_build_object('setNum', 1, 'completedReps', null, 'completedWeight', 135,
                           'completedTime', null, 'completedDistance', null,
                           'setLoggedAt', '2026-12-30T10:00:20Z',
                           'repsAt', null, 'weightAt', '2026-12-30T10:00:20Z',
                           'timeAt', null, 'distanceAt', null,
                           'clearedFields', '[]'::jsonb, 'completed', true),
        jsonb_build_object('setNum', 2, 'completedReps', null, 'completedWeight', 135,
                           'setLoggedAt', '2026-12-30T10:02:00Z',
                           'repsAt', '2026-12-30T10:02:00Z', 'weightAt', '2026-12-30T10:01:00Z',
                           'clearedFields', jsonb_build_array('completedReps'), 'completed', false)
      )
    ))
  ));
  s1 := saved->'exercises'->0->'sets'->0;
  s2 := saved->'exercises'->0->'sets'->1;
  RESET ROLE;
  IF (s1->>'completedReps') = '10' AND (s1->>'completedWeight') = '135' AND (s1->>'completedTime') = '0:45'
     AND (s2->>'completedReps') IS NULL AND (s2->>'completedWeight') = '135' THEN
    INSERT INTO test_results(name, status, detail) VALUES ('N1-real-json-merge', 'PASS', 'Set1 reps=10,w=135,t=0:45; Set2 explicit clear reps=NULL,w=135');
  ELSE
    INSERT INTO test_results(name, status, detail) VALUES ('N1-real-json-merge', 'FAIL', format('s1=%s s2=%s', s1, s2));
  END IF;
END $$;

-- ============================================================================
-- N4: Watch finishes first -> Legacy Coach finishes second (a) DURING session, (b) AFTER session ends
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  coach1 uuid := '33333333-3333-3333-3333-333333333333';
  local_now timestamp := now() AT TIME ZONE 'America/Los_Angeles';
  cur_date date := local_now::date;
  cur_slot int := extract(hour from local_now)::int * 60 + extract(minute from local_now)::int;
  b_id uuid;
  cnt_a int;
  sets_a int;
  cnt_b int;
BEGIN
  -- Part A: During active booking
  INSERT INTO public.bookings(client_id, trainer_id, date, slot_min, duration_min, session_type)
  VALUES (c1, coach1, cur_date, greatest(0, cur_slot - 10), 60, 'semi-private') RETURNING id INTO b_id;

  PERFORM pg_temp.as_user(c1);
  PERFORM public.watch_upsert_own_set(cur_date, 'day-n4a', 'prog1', 'Squat', 1, 'reps', 8, now(), 'att-n4a');
  PERFORM public.watch_append_own_log(jsonb_build_object(
    'id', 'att-n4a', 'date', cur_date::text, 'dayId', 'day-n4a', 'watchShared', true,
    'exercises', jsonb_build_array(jsonb_build_object('name', 'Squat', 'sets', jsonb_build_array(
      jsonb_build_object('setNum', 1, 'completedReps', 8, 'repsAt', now()::text)
    )))
  ));
  RESET ROLE;

  PERFORM pg_temp.as_user(coach1);
  PERFORM public.append_workout_log(c1, jsonb_build_object(
    'id', 'att-n4a', 'date', cur_date::text, 'dayId', 'day-n4a', 'watchShared', true,
    'exercises', jsonb_build_array(jsonb_build_object('name', 'Squat', 'sets', jsonb_build_array(
      jsonb_build_object('setNum', 2, 'completedReps', 6, 'repsAt', now()::text)
    )))
  ));
  RESET ROLE;

  SELECT count(*), max(jsonb_array_length(l->'exercises'->0->'sets'))
    INTO cnt_a, sets_a
    FROM public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') l
   WHERE cr.profile_id = c1 AND l->>'dayId' = 'day-n4a';

  -- Part B: Watch finishes during booking, then booking ends (moved to 3 hours ago), THEN Coach finishes
  PERFORM pg_temp.as_user(c1);
  PERFORM public.watch_upsert_own_set(cur_date, 'day-n4b', 'prog1', 'Deadlift', 1, 'reps', 5, now(), 'att-n4b');
  PERFORM public.watch_append_own_log(jsonb_build_object(
    'id', 'att-n4b', 'date', cur_date::text, 'dayId', 'day-n4b', 'watchShared', true,
    'exercises', jsonb_build_array(jsonb_build_object('name', 'Deadlift', 'sets', jsonb_build_array(
      jsonb_build_object('setNum', 1, 'completedReps', 5, 'repsAt', now()::text)
    )))
  ));
  RESET ROLE;

  -- Booking window expires (past >15 min grace)
  DELETE FROM public.bookings WHERE id = b_id;

  PERFORM pg_temp.as_user(coach1);
  PERFORM public.append_workout_log(c1, jsonb_build_object(
    'id', 'att-n4b', 'date', cur_date::text, 'dayId', 'day-n4b', 'watchShared', true,
    'exercises', jsonb_build_array(jsonb_build_object('name', 'Deadlift', 'sets', jsonb_build_array(
      jsonb_build_object('setNum', 2, 'completedReps', 5, 'repsAt', now()::text)
    )))
  ));
  RESET ROLE;

  SELECT count(*) INTO cnt_b
    FROM public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') l
   WHERE cr.profile_id = c1 AND l->>'dayId' = 'day-n4b';

  INSERT INTO test_results(name, status, detail) VALUES (
    'N4a-watch-first-during-session',
    CASE WHEN cnt_a = 1 AND sets_a = 2 THEN 'PASS' ELSE 'FAIL' END,
    format('logs=%s sets=%s', cnt_a, sets_a)
  );
  INSERT INTO test_results(name, status, detail) VALUES (
    'N4b-watch-first-coach-after-grace',
    CASE WHEN cnt_b = 1 THEN 'PASS' ELSE 'FAIL' END,
    format('logs=%s (expected 1 merged log, got %s)', cnt_b, cnt_b)
  );
END $$;

-- ============================================================================
-- N5: Same-day Workout #2 during ACTIVE session (mirror resurrection check!)
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  coach1 uuid := '33333333-3333-3333-3333-333333333333';
  local_now timestamp := now() AT TIME ZONE 'America/Los_Angeles';
  cur_date date := local_now::date;
  cur_slot int := extract(hour from local_now)::int * 60 + extract(minute from local_now)::int;
  b_id uuid;
  r_reps int;
  r_weight numeric;
  r_att text;
  r_ended timestamptz;
BEGIN
  INSERT INTO public.bookings(client_id, trainer_id, date, slot_min, duration_min, session_type)
  VALUES (c1, coach1, cur_date, greatest(0, cur_slot - 10), 60, 'semi-private') RETURNING id INTO b_id;

  -- Workout #1 logs reps=10, then ends via end_live_logs
  PERFORM pg_temp.as_user(c1);
  PERFORM public.watch_upsert_own_set(cur_date, 'day-n5', 'prog1', 'Row', 1, 'reps', 10, now() - interval '2 minutes', 'att-n5-1');
  PERFORM public.end_live_logs(c1, cur_date, 'day-n5');
  -- Workout #2 logs ONLY weight=145 during active booking -> mirrors to live_set_logs
  PERFORM public.watch_upsert_own_set(cur_date, 'day-n5', 'prog1', 'Row', 1, 'weight', 145, now(), 'att-n5-2');
  RESET ROLE;

  SELECT reps, weight, attempt_id, ended_at INTO r_reps, r_weight, r_att, r_ended
    FROM public.live_set_logs
   WHERE client_id = c1 AND log_date = cur_date AND day_id = 'day-n5' AND exercise_name = 'Row' AND set_num = 1;

  DELETE FROM public.bookings WHERE id = b_id;

  INSERT INTO test_results(name, status, detail) VALUES (
    'N5-mirror-resurrection-active-session',
    CASE WHEN r_reps IS NULL AND r_weight = 145 AND r_att = 'att-n5-2' AND r_ended IS NULL THEN 'PASS' ELSE 'FAIL' END,
    format('reps=%s weight=%s att=%s ended=%s', r_reps, r_weight, r_att, r_ended)
  );
END $$;

-- ============================================================================
-- SB-1: LIVE DATA BUG — Stale unclosed session_runs from 30 days ago (8 exist on live!)
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  coach1 uuid := '33333333-3333-3333-3333-333333333333';
  old_date date := current_date - 30;
  active_today boolean;
BEGIN
  INSERT INTO public.bookings(client_id, trainer_id, date, slot_min, duration_min, session_type)
  VALUES (c1, coach1, old_date, 600, 60, 'semi-private');
  INSERT INTO public.session_runs(trainer_id, date, slot_min, session_type, started_at, ended_at)
  VALUES (coach1, old_date, 600, 'semi-private', now() - interval '30 days', null);

  SELECT public.watch_session_active(c1, current_date, 'day-solo') INTO active_today;

  DELETE FROM public.session_runs WHERE date = old_date;
  DELETE FROM public.bookings WHERE date = old_date;

  INSERT INTO test_results(name, status, detail) VALUES (
    'SB1-stale-unclosed-session-run',
    CASE WHEN NOT active_today THEN 'PASS' ELSE 'FAIL' END,
    format('watch_session_active today with 30-day-old open session_run = %s (expected false)', active_today)
  );
END $$;

-- ============================================================================
-- SB-2: LIVE DATA BUG — Early-cancel / late-cancel / no-show booking (cancelled_at IS NULL!)
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  coach1 uuid := '33333333-3333-3333-3333-333333333333';
  local_now timestamp := now() AT TIME ZONE 'America/Los_Angeles';
  cur_date date := local_now::date;
  cur_slot int := extract(hour from local_now)::int * 60 + extract(minute from local_now)::int;
  b_id uuid;
  active_ec boolean;
  active_ns boolean;
BEGIN
  INSERT INTO public.bookings(client_id, trainer_id, date, slot_min, duration_min, session_type, attendance_status, cancelled_at)
  VALUES (c1, coach1, cur_date, greatest(0, cur_slot - 5), 60, 'semi-private', 'early-cancel', null) RETURNING id INTO b_id;
  SELECT public.watch_session_active(c1, cur_date, 'day-ec') INTO active_ec;

  UPDATE public.bookings SET attendance_status = 'no-show' WHERE id = b_id;
  SELECT public.watch_session_active(c1, cur_date, 'day-ec') INTO active_ns;

  DELETE FROM public.bookings WHERE id = b_id;

  INSERT INTO test_results(name, status, detail) VALUES (
    'SB2-cancelled-or-noshow-attendance-status',
    CASE WHEN (NOT active_ec) AND (NOT active_ns) THEN 'PASS' ELSE 'FAIL' END,
    format('early-cancel active=%s, no-show active=%s (expected both false)', active_ec, active_ns)
  );
END $$;

-- ============================================================================
-- SB-3: COACH UI PATH — Coach SELECT * FROM watch_live_sets during active booked session!
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  coach1 uuid := '33333333-3333-3333-3333-333333333333';
  owner1 uuid := '44444444-4444-4444-4444-444444444444';
  local_now timestamp := now() AT TIME ZONE 'America/Los_Angeles';
  cur_date date := local_now::date;
  cur_slot int := extract(hour from local_now)::int * 60 + extract(minute from local_now)::int;
  b_id uuid;
  coach_wls int;
  coach_lsl int;
  coach_open text;
  owner_wls int;
BEGIN
  INSERT INTO public.bookings(client_id, trainer_id, date, slot_min, duration_min, session_type)
  VALUES (c1, coach1, cur_date, greatest(0, cur_slot - 5), 60, 'semi-private') RETURNING id INTO b_id;

  PERFORM pg_temp.as_user(c1);
  PERFORM public.watch_upsert_own_set(cur_date, 'day-sb3', 'prog1', 'Plank', 1, 'reps', 1, now(), 'att-sb3');
  PERFORM public.watch_upsert_own_set(cur_date, 'day-sb3', 'prog1', 'Plank', 1, 'time', null, now(), 'att-sb3', '1:30', false);
  RESET ROLE;

  PERFORM pg_temp.as_user(coach1);
  coach_open := public.watch_open_attempt(c1, cur_date, 'day-sb3');
  SELECT count(*) INTO coach_wls FROM public.watch_live_sets WHERE client_id = c1 AND day_id = 'day-sb3';
  SELECT count(*) INTO coach_lsl FROM public.live_set_logs WHERE client_id = c1 AND day_id = 'day-sb3';
  RESET ROLE;

  PERFORM pg_temp.as_user(owner1);
  SELECT count(*) INTO owner_wls FROM public.watch_live_sets WHERE client_id = c1 AND day_id = 'day-sb3';
  RESET ROLE;

  DELETE FROM public.bookings WHERE id = b_id;

  INSERT INTO test_results(name, status, detail) VALUES (
    'SB3-coach-reads-watch-live-sets-during-booking',
    CASE WHEN coach_open = 'att-sb3' AND coach_wls = 1 AND coach_lsl = 1 THEN 'PASS' ELSE 'FAIL' END,
    format('coach watch_open_attempt=%s, watch_live_sets=%s (expected 1), live_set_logs=%s, owner watch_live_sets=%s', coach_open, coach_wls, coach_lsl, owner_wls)
  );
END $$;

-- ============================================================================
-- SB-4: Booking starts MID-WORKOUT, coach opens session WITHOUT logging a set
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  coach1 uuid := '33333333-3333-3333-3333-333333333333';
  local_now timestamp := now() AT TIME ZONE 'America/Los_Angeles';
  cur_date date := local_now::date;
  cur_slot int := extract(hour from local_now)::int * 60 + extract(minute from local_now)::int;
  b_id uuid;
  coach_wls int;
  coach_lsl int;
BEGIN
  -- Client logs Set 1 SOLO before booking starts (not mirrored to live_set_logs)
  PERFORM pg_temp.as_user(c1);
  PERFORM public.watch_upsert_own_set(cur_date, 'day-sb4', 'prog1', 'Press', 1, 'reps', 10, now(), 'att-sb4');
  RESET ROLE;

  -- Booking window starts now
  INSERT INTO public.bookings(client_id, trainer_id, date, slot_min, duration_min, session_type)
  VALUES (c1, coach1, cur_date, greatest(0, cur_slot - 5), 60, 'semi-private') RETURNING id INTO b_id;

  -- Coach opens session (does NOT log a set yet; queries live_set_logs + watch_live_sets)
  PERFORM pg_temp.as_user(coach1);
  SELECT count(*) INTO coach_wls FROM public.watch_live_sets WHERE client_id = c1 AND day_id = 'day-sb4';
  SELECT count(*) INTO coach_lsl FROM public.live_set_logs WHERE client_id = c1 AND day_id = 'day-sb4';
  RESET ROLE;

  DELETE FROM public.bookings WHERE id = b_id;

  INSERT INTO test_results(name, status, detail) VALUES (
    'SB4-booking-starts-mid-workout-coach-sees-earlier-sets',
    CASE WHEN (coach_wls + coach_lsl) >= 1 THEN 'PASS' ELSE 'FAIL' END,
    format('coach watch_live_sets=%s, live_set_logs=%s (expected >=1)', coach_wls, coach_lsl)
  );
END $$;

-- ============================================================================
-- SB-5: Session ends mid-workout -> Coach immediately loses visibility; Owner keeps it
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  coach1 uuid := '33333333-3333-3333-3333-333333333333';
  owner1 uuid := '44444444-4444-4444-4444-444444444444';
  local_now timestamp := now() AT TIME ZONE 'America/Los_Angeles';
  cur_date date := local_now::date;
  cur_slot int := extract(hour from local_now)::int * 60 + extract(minute from local_now)::int;
  b_id uuid;
  sr_id uuid;
  coach_lsl_during int;
  coach_lsl_after int;
  coach_open_after text;
  owner_lsl_after int;
BEGIN
  INSERT INTO public.bookings(client_id, trainer_id, date, slot_min, duration_min, session_type)
  VALUES (c1, coach1, cur_date, greatest(0, cur_slot - 5), 60, 'semi-private') RETURNING id INTO b_id;
  INSERT INTO public.session_runs(trainer_id, date, slot_min, session_type)
  VALUES (coach1, cur_date, greatest(0, cur_slot - 5), 'semi-private') RETURNING id INTO sr_id;

  PERFORM pg_temp.as_user(c1);
  PERFORM public.watch_upsert_own_set(cur_date, 'day-sb5', 'prog1', 'Curl', 1, 'reps', 12, now(), 'att-sb5');
  RESET ROLE;

  PERFORM pg_temp.as_user(coach1);
  SELECT count(*) INTO coach_lsl_during FROM public.live_set_logs WHERE client_id = c1 AND day_id = 'day-sb5';
  RESET ROLE;

  -- Coach ends the scheduled session
  UPDATE public.session_runs SET ended_at = now() WHERE id = sr_id;

  PERFORM pg_temp.as_user(coach1);
  SELECT count(*) INTO coach_lsl_after FROM public.live_set_logs WHERE client_id = c1 AND day_id = 'day-sb5';
  coach_open_after := public.watch_open_attempt(c1, cur_date, 'day-sb5');
  RESET ROLE;

  PERFORM pg_temp.as_user(owner1);
  SELECT count(*) INTO owner_lsl_after FROM public.live_set_logs WHERE client_id = c1 AND day_id = 'day-sb5';
  RESET ROLE;

  DELETE FROM public.session_runs WHERE id = sr_id;
  DELETE FROM public.bookings WHERE id = b_id;

  INSERT INTO test_results(name, status, detail) VALUES (
    'SB5-session-ends-hides-from-coach-keeps-owner',
    CASE WHEN coach_lsl_during = 1 AND coach_lsl_after = 0 AND coach_open_after IS NULL AND owner_lsl_after = 1 THEN 'PASS' ELSE 'FAIL' END,
    format('during=%s after_coach=%s open_after=%s owner_after=%s', coach_lsl_during, coach_lsl_after, coach_open_after, owner_lsl_after)
  );
END $$;

-- ============================================================================
-- SB-8: Phone-only user (no watch) — Coach still reads ordinary live_set_logs outside booking
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  coach1 uuid := '33333333-3333-3333-3333-333333333333';
  coach_sees int;
BEGIN
  PERFORM pg_temp.as_user(c1);
  PERFORM public.upsert_live_set(c1, current_date, 'day-phone-only', 'prog1', 'Lunge', 1, 'reps', 15, now());
  RESET ROLE;

  PERFORM pg_temp.as_user(coach1);
  SELECT count(*) INTO coach_sees FROM public.live_set_logs WHERE client_id = c1 AND day_id = 'day-phone-only';
  RESET ROLE;

  INSERT INTO test_results(name, status, detail) VALUES (
    'SB8-phone-only-coach-reads-ordinary-live-rows',
    CASE WHEN coach_sees = 1 THEN 'PASS' ELSE 'FAIL' END,
    format('coach_sees=%s (expected 1)', coach_sees)
  );
END $$;

-- ============================================================================
-- SB-9: end_live_logs(client, date, NULL) — does it close watch_attempts?
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  st text;
BEGIN
  PERFORM pg_temp.as_user(c1);
  PERFORM public.watch_upsert_own_set(current_date, 'day-sb9', 'prog1', 'Dip', 1, 'reps', 10, now(), 'att-sb9');
  PERFORM public.end_live_logs(c1, current_date, NULL);
  RESET ROLE;

  SELECT status INTO st FROM public.watch_attempts WHERE attempt_id = 'att-sb9';

  INSERT INTO test_results(name, status, detail) VALUES (
    'SB9-end-live-logs-null-day-closes-watch-attempts',
    CASE WHEN st = 'finished' THEN 'PASS' ELSE 'FAIL' END,
    format('watch_attempts.status=%s (expected finished)', st)
  );
END $$;

-- ============================================================================
-- SB-11: Security — check watch_lock / internal helper grants & cross-client isolation
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  c2 uuid := '22222222-2222-2222-2222-222222222222';
  coach1 uuid := '33333333-3333-3333-3333-333333333333';
  c2_sees int;
  anon_can_lock boolean;
  auth_can_lock boolean;
  anon_can_wsa boolean;
  c2_blocked boolean := false;
  coach_own_blocked boolean := false;
BEGIN
  SELECT has_function_privilege('anon', 'public.watch_lock(uuid)', 'EXECUTE') INTO anon_can_lock;
  SELECT has_function_privilege('authenticated', 'public.watch_lock(uuid)', 'EXECUTE') INTO auth_can_lock;
  SELECT has_function_privilege('anon', 'public.watch_session_active(uuid, date, text)', 'EXECUTE') INTO anon_can_wsa;

  PERFORM pg_temp.as_user(c2);
  SELECT count(*) INTO c2_sees FROM public.watch_live_sets WHERE client_id = c1;
  BEGIN
    PERFORM public.watch_open_attempt(c1, current_date, 'day-sb9');
  EXCEPTION WHEN OTHERS THEN c2_blocked := true;
  END;
  RESET ROLE;

  PERFORM pg_temp.as_user(coach1);
  BEGIN
    PERFORM public.watch_upsert_own_set(current_date, 'day-sec', 'prog1', 'Bench', 1, 'reps', 5, now(), 'att-sec');
  EXCEPTION WHEN OTHERS THEN coach_own_blocked := true;
  END;
  RESET ROLE;

  INSERT INTO test_results(name, status, detail) VALUES (
    'SB11-security-isolation-and-grants',
    CASE WHEN c2_sees = 0 AND c2_blocked AND coach_own_blocked AND NOT anon_can_wsa AND NOT anon_can_lock THEN 'PASS' ELSE 'FAIL' END,
    format('c2_sees=%s c2_blocked=%s coach_own_blocked=%s anon_wsa=%s anon_watch_lock=%s auth_watch_lock=%s',
           c2_sees, c2_blocked, coach_own_blocked, anon_can_wsa, anon_can_lock, auth_can_lock)
  );
END $$;


-- ============================================================================
-- SB-7: Solo Watch workout (no booking) + Client finishes on iPhone with own id
-- ============================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  cnt_diff int;
BEGIN
  PERFORM pg_temp.as_user(c1);
  PERFORM public.watch_upsert_own_set(current_date, 'day-sb7', 'prog1', 'Pullup', 1, 'reps', 10, now(), 'att-sb7');
  PERFORM public.watch_append_own_log(jsonb_build_object(
    'id', 'att-sb7', 'date', current_date::text, 'dayId', 'day-sb7', 'watchShared', true,
    'exercises', jsonb_build_array(jsonb_build_object('name', 'Pullup', 'sets', jsonb_build_array(
      jsonb_build_object('setNum', 1, 'completedReps', 10, 'repsAt', now()::text)
    )))
  ));
  PERFORM public.append_watch_workout_log(c1, jsonb_build_object(
    'id', 'att-sb7', 'date', current_date::text, 'dayId', 'day-sb7', 'watchShared', true,
    'exercises', jsonb_build_array(jsonb_build_object('name', 'Pullup', 'sets', jsonb_build_array(
      jsonb_build_object('setNum', 2, 'completedReps', 8, 'repsAt', now()::text)
    )))
  ));
  RESET ROLE;

  SELECT count(*) INTO cnt_diff
    FROM public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') l
   WHERE cr.profile_id = c1 AND l->>'dayId' = 'day-sb7';

  INSERT INTO test_results(name, status, detail) VALUES (
    'SB7-solo-watch-then-own-iphone-finish',
    CASE WHEN cnt_diff = 1 THEN 'PASS' ELSE 'FAIL' END,
    format('logs=%s (expected 1 merged log, got %s)', cnt_diff, cnt_diff)
  );
END $$;

SELECT id, name, status, detail FROM test_results ORDER BY id;

