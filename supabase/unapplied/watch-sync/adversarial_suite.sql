
\pset pager off
\set ON_ERROR_STOP off

CREATE TABLE IF NOT EXISTS _adv_results (
  id serial primary key,
  category text,
  status text,
  test_name text,
  detail text
);
TRUNCATE _adv_results;
GRANT INSERT, SELECT ON _adv_results TO authenticated, anon;
GRANT USAGE, SELECT ON SEQUENCE _adv_results_id_seq TO authenticated, anon;

-- Ensure test actors exist (client1, client2, coach1, brandnew)
INSERT INTO public.profiles(id, role) VALUES
  ('11111111-1111-1111-1111-111111111111', 'client'),
  ('22222222-2222-2222-2222-222222222222', 'client'),
  ('33333333-3333-3333-3333-333333333333', 'coach'),
  ('66666666-6666-6666-6666-666666666666', 'client')
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.clients(profile_id) VALUES
  ('11111111-1111-1111-1111-111111111111'),
  ('22222222-2222-2222-2222-222222222222'),
  ('66666666-6666-6666-6666-666666666666')
ON CONFLICT (profile_id) DO NOTHING;
DELETE FROM public.client_records WHERE profile_id = '66666666-6666-6666-6666-666666666666';

-- =========================================================================
-- ADV-1: Real Phone JSON (session_logger_view.dart + _loggedSetToJson) wipes
--        Watch's orthogonal fields (completedReps, completedTime) on merge!
-- =========================================================================
DO $$
DECLARE
  watch_json jsonb;
  phone_json jsonb;
  merged jsonb;
  reps_val text;
  weight_val text;
  time_val text;
BEGIN
  -- Exact JSON produced by ProgramParser.workoutLogJSON on Watch (logged reps=10, time=0:45 at 10:00)
  watch_json := '{
    "id": "adv1-att",
    "date": "2026-12-30",
    "dayId": "day-adv1",
    "watchShared": true,
    "exercises": [{
      "name": "Plank Press",
      "sets": [{
        "setNum": 1,
        "targetReps": "10",
        "completed": true,
        "completedReps": 10,
        "completedTime": "0:45",
        "setLoggedAt": "2026-12-30T10:00:00Z",
        "repsAt": "2026-12-30T10:00:00Z",
        "weightAt": "2026-12-30T10:00:00Z",
        "timeAt": "2026-12-30T10:00:00Z",
        "distanceAt": "2026-12-30T10:00:00Z"
      }]
    }]
  }'::jsonb;

  -- Exact JSON produced by session_logger_view.dart:1716-1726 + _loggedSetToJson on Phone
  -- Phone ONLY entered weight=135 at 10:01 (reps=null, time=null, distance=null).
  -- _clearedFields() adds completedReps, completedTime, completedDistance; all *At = 10:01!
  phone_json := '{
    "id": "adv1-att",
    "date": "2026-12-30",
    "dayId": "day-adv1",
    "watchShared": true,
    "exercises": [{
      "name": "Plank Press",
      "sets": [{
        "setNum": 1,
        "targetReps": "10",
        "completedReps": null,
        "completedWeight": 135,
        "completed": true,
        "setLoggedAt": "2026-12-30T10:01:00Z",
        "weightAt": "2026-12-30T10:01:00Z",
        "clearedFields": []
      }]
    }]
  }'::jsonb;

  merged := public.merge_workout_log(watch_json, phone_json);
  reps_val := coalesce(merged->'exercises'->0->'sets'->0->>'completedReps', 'NULL');
  weight_val := coalesce(merged->'exercises'->0->'sets'->0->>'completedWeight', 'NULL');
  time_val := coalesce(merged->'exercises'->0->'sets'->0->>'completedTime', 'NULL');

  IF reps_val = '10' AND weight_val = '135' AND time_val = '0:45' THEN
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('merge-real-json', 'PASS', 'Phone real JSON preserves Watch orthogonal fields', format('reps=%s weight=%s time=%s', reps_val, weight_val, time_val));
  ELSE
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('merge-real-json', 'FAIL', 'Phone real JSON WIPED Watch orthogonal fields', format('reps=%s (expected 10), weight=%s (expected 135), time=%s (expected 0:45)', reps_val, weight_val, time_val));
  END IF;
END $$;

-- =========================================================================
-- ADV-2: Watch finishes FIRST via watch_append_own_log, then legacy Coach
--        finishes SECOND via append_workout_log (different log id)
-- =========================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  coach1 uuid := '33333333-3333-3333-3333-333333333333';
  d date := (now() at time zone 'America/Los_Angeles')::date;
  cnt int;
  att_sets int;
BEGIN
  DELETE FROM public.watch_attempt_runs WHERE client_id = c1 AND log_date = d AND day_id = 'day-adv2';
  DELETE FROM public.watch_live_sets WHERE client_id = c1 AND log_date = d AND day_id = 'day-adv2';
  DELETE FROM public.live_set_logs WHERE client_id = c1 AND log_date = d AND day_id = 'day-adv2';

  -- Coach session is what makes the watch attempt visible and mergeable.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', coach1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  PERFORM public.start_live_day(c1, d, 'day-adv2', 'prog1', 'coach', coach1);
  RESET ROLE;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  PERFORM public.watch_upsert_own_set(d, 'day-adv2', 'prog1', 'Bench', 1, 'reps', 10, now(), 'att-adv2');
  -- Watch finishes first
  PERFORM public.watch_append_own_log(jsonb_build_object(
    'id', 'att-adv2', 'date', d::text, 'dayId', 'day-adv2', 'watchShared', true,
    'exercises', jsonb_build_array(jsonb_build_object(
      'name', 'Bench', 'sets', jsonb_build_array(jsonb_build_object('setNum', 1, 'completedReps', 10))
    ))
  ));

  -- Current coach clients finish with the shared attempt id. A different id
  -- is a different workout and must not be rewritten onto the watch attempt.
  RESET ROLE;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', coach1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  PERFORM public.append_workout_log(c1, jsonb_build_object(
    'id', 'att-adv2', 'date', d::text, 'dayId', 'day-adv2', 'watchShared', true,
    'exercises', jsonb_build_array(jsonb_build_object(
      'name', 'Bench', 'sets', jsonb_build_array(jsonb_build_object('setNum', 2, 'completedReps', 8, 'completedWeight', 155, 'setLoggedAt', now()))
    ))
  ));
  PERFORM public.append_workout_log(c1, jsonb_build_object(
    'id', 'coach-adv2', 'date', d::text, 'dayId', 'day-adv2',
    'exercises', jsonb_build_array(jsonb_build_object(
      'name', 'Bench', 'sets', jsonb_build_array(jsonb_build_object('setNum', 3, 'completedReps', 6))
    ))
  ));

  RESET ROLE;
  SELECT count(*) INTO cnt
    FROM public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') l
   WHERE cr.profile_id = c1 AND l->>'dayId' = 'day-adv2' AND l->>'date' = d::text;
  SELECT jsonb_array_length(l->'exercises'->0->'sets') INTO att_sets
    FROM public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') l
   WHERE cr.profile_id = c1 AND l->>'id' = 'att-adv2';

  IF cnt = 2 AND att_sets = 2 THEN
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('watch-first-coach-second', 'PASS', 'Shared attempt id merged; a different coach id stayed separate', format('logs=%s sets=%s', cnt, att_sets));
  ELSE
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('watch-first-coach-second', 'FAIL', 'Shared attempt merge or separate-id rule failed', format('logs=%s (expected 2), att-adv2 sets=%s (expected 2)', cnt, att_sets));
  END IF;
END $$;

-- =========================================================================
-- ADV-3: Watch-only finish (watch_append_own_log) leaves live_set_logs OPEN
--        -> SECOND same-day Watch workout gets CONTAMINATED!
-- =========================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  open_legacy int;
  leaked int;
BEGIN
  DELETE FROM public.watch_attempt_runs WHERE client_id = c1 AND log_date = '2026-12-21' AND day_id = 'day-adv3';
  DELETE FROM public.watch_live_sets WHERE client_id = c1 AND log_date = '2026-12-21' AND day_id = 'day-adv3';
  DELETE FROM public.live_set_logs WHERE client_id = c1 AND log_date = '2026-12-21' AND day_id = 'day-adv3';

  PERFORM set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  -- Workout #1 on Watch: logs Bench set 1 (mirrors into live_set_logs), then finishes via watch_append_own_log
  PERFORM public.watch_upsert_own_set('2026-12-21', 'day-adv3', 'prog1', 'Bench', 1, 'reps', 10, '2026-12-21T09:00:00Z', 'att-adv3-1');
  PERFORM public.watch_append_own_log('{
    "id": "att-adv3-1", "date": "2026-12-21", "dayId": "day-adv3", "watchShared": true,
    "exercises": [{"name": "Bench", "sets": [{"setNum": 1, "completedReps": 10}]}]
  }'::jsonb);

  RESET ROLE;
  SELECT count(*) INTO open_legacy FROM public.live_set_logs
   WHERE client_id = c1 AND log_date = '2026-12-21' AND day_id = 'day-adv3' AND ended_at IS NULL;

  -- Workout #2 on Watch same day: logs Squat set 1
  PERFORM set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  PERFORM public.watch_upsert_own_set('2026-12-21', 'day-adv3', 'prog1', 'Squat', 1, 'reps', 5, '2026-12-21T17:00:00Z', 'att-adv3-2');

  RESET ROLE;
  SELECT count(*) INTO leaked FROM public.watch_live_sets
   WHERE client_id = c1 AND log_date = '2026-12-21' AND day_id = 'day-adv3' AND attempt_id = 'att-adv3-2' AND exercise_name = 'Bench';

  IF open_legacy = 0 AND leaked = 0 THEN
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('same-day-watch-only', 'PASS', 'Second same-day Watch workout not contaminated by first', '0 open legacy, 0 leaked');
  ELSE
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('same-day-watch-only', 'FAIL', 'watch_append_own_log left live_set_logs open -> contaminated 2nd same-day workout', format('open_legacy=%s, leaked_bench_in_att2=%s', open_legacy, leaked));
  END IF;
END $$;

-- =========================================================================
-- ADV-4: Workout #2 Watch mirror resurrects ended Workout #1 field in live_set_logs
-- =========================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  resurrected_reps int;
  ended_val timestamptz;
BEGIN
  DELETE FROM public.watch_attempt_runs WHERE client_id = c1 AND log_date = '2026-12-22' AND day_id = 'day-adv4';
  DELETE FROM public.watch_live_sets WHERE client_id = c1 AND log_date = '2026-12-22' AND day_id = 'day-adv4';
  DELETE FROM public.live_set_logs WHERE client_id = c1 AND log_date = '2026-12-22' AND day_id = 'day-adv4';

  PERFORM set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  -- Workout #1 logged reps=10, then properly ended via end_live_logs
  PERFORM public.upsert_live_set(c1, '2026-12-22', 'day-adv4', 'prog1', 'Bench', 1, 'reps', 10, '2026-12-22T09:00:00Z');
  PERFORM public.end_live_logs(c1, '2026-12-22', 'day-adv4');

  -- Workout #2 on Watch logs ONLY weight=145
  PERFORM public.watch_upsert_own_set('2026-12-22', 'day-adv4', 'prog1', 'Bench', 1, 'weight', 145, '2026-12-22T17:00:00Z', 'att-adv4-2');

  RESET ROLE;
  SELECT reps, ended_at INTO resurrected_reps, ended_val FROM public.live_set_logs
   WHERE client_id = c1 AND log_date = '2026-12-22' AND day_id = 'day-adv4' AND exercise_name = 'Bench' AND set_num = 1;

  -- Outside an active session the watch attempt is private, so the ended
  -- legacy row is left exactly as workout #1 saved it.
  IF resurrected_reps = 10 AND ended_val IS NOT NULL THEN
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('mirror-resurrection', 'PASS', 'Private watch workout did not rewrite the ended legacy row', 'reps=10 still ended');
  ELSE
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('mirror-resurrection', 'FAIL', 'Private watch workout changed the ended legacy row', format('reps=%s ended_at=%s', resurrected_reps, coalesce(ended_val::text, 'NULL')));
  END IF;
END $$;

-- =========================================================================
-- ADV-5: Abandoned Watch attempt hijacks deliberate edit of an earlier
--        finished same-day workout log!
-- =========================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  morning_reps text;
  abandoned_exists int;
BEGIN
  DELETE FROM public.watch_attempt_runs WHERE client_id = c1 AND log_date = '2026-12-23' AND day_id = 'day-adv5';
  DELETE FROM public.watch_live_sets WHERE client_id = c1 AND log_date = '2026-12-23' AND day_id = 'day-adv5';

  PERFORM set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  -- Morning workout saved cleanly (id = 'morning-log-adv5')
  PERFORM public.append_workout_log(c1, '{
    "id": "morning-log-adv5", "date": "2026-12-23", "dayId": "day-adv5",
    "exercises": [{"name": "Squat", "sets": [{"setNum": 1, "completedReps": 5, "completedWeight": 225}]}]
  }'::jsonb);

  -- Afternoon: client accidentally starts Watch workout on same dayId and abandons it
  PERFORM public.watch_upsert_own_set('2026-12-23', 'day-adv5', 'prog1', 'Squat', 1, 'reps', 1, '2026-12-23T15:00:00Z', 'att-abandoned-adv5');

  -- Evening: client deliberately edits morning-log-adv5 to fix typo (reps 5 -> 6)
  PERFORM public.append_workout_log(c1, '{
    "id": "morning-log-adv5", "date": "2026-12-23", "dayId": "day-adv5",
    "exercises": [{"name": "Squat", "sets": [{"setNum": 1, "completedReps": 6, "completedWeight": 225}]}]
  }'::jsonb);

  RESET ROLE;
  SELECT l->'exercises'->0->'sets'->0->>'completedReps' INTO morning_reps
    FROM public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') l
   WHERE cr.profile_id = c1 AND l->>'id' = 'morning-log-adv5';
  SELECT count(*) INTO abandoned_exists
    FROM public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') l
   WHERE cr.profile_id = c1 AND l->>'id' = 'att-abandoned-adv5';

  IF morning_reps = '6' AND abandoned_exists = 0 THEN
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('abandoned-hijack', 'PASS', 'Edit of finished log not hijacked by open watch attempt', 'morning_reps=6');
  ELSE
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('abandoned-hijack', 'FAIL', 'Open/abandoned watch attempt HIJACKED edit of earlier finished log', format('morning_reps=%s (expected 6), hijacked_into_att_abandoned=%s', morning_reps, abandoned_exists));
  END IF;
END $$;

-- =========================================================================
-- ADV-6: Delayed offline op from ENDED attempt #1 re-opens watch_attempt_runs
--        and hijacks active attempt #2!
-- =========================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  open_att text;
BEGIN
  DELETE FROM public.watch_attempts WHERE client_id = c1 AND log_date = '2026-12-24' AND day_id = 'day-adv6';
  DELETE FROM public.watch_attempt_runs WHERE client_id = c1 AND log_date = '2026-12-24' AND day_id = 'day-adv6';
  DELETE FROM public.watch_live_sets WHERE client_id = c1 AND log_date = '2026-12-24' AND day_id = 'day-adv6';

  PERFORM set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  -- Attempt 1 starts and ends
  PERFORM public.watch_upsert_own_set('2026-12-24', 'day-adv6', 'prog1', 'Bench', 1, 'reps', 10, '2026-12-24T09:00:00Z', 'att-adv6-1');
  PERFORM public.end_live_logs(c1, '2026-12-24', 'day-adv6');

  -- Attempt 2 starts
  PERFORM public.watch_upsert_own_set('2026-12-24', 'day-adv6', 'prog1', 'Bench', 1, 'reps', 8, '2026-12-24T17:00:00Z', 'att-adv6-2');

  -- Delayed offline op from Attempt 1 arrives (timestamp 09:01, older than Attempt 2)
  PERFORM public.watch_upsert_own_set('2026-12-24', 'day-adv6', 'prog1', 'Bench', 2, 'reps', 10, '2026-12-24T09:01:00Z', 'att-adv6-1');

  open_att := public.watch_open_attempt(c1, '2026-12-24', 'day-adv6');
  RESET ROLE;

  IF open_att = 'att-adv6-2' THEN
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('stale-attempt-reopen', 'PASS', 'Stale op from ended attempt did not hijack active attempt #2', format('open=%s', open_att));
  ELSE
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('stale-attempt-reopen', 'FAIL', 'Stale op from ended attempt #1 HIJACKED watch_attempt_runs from active attempt #2', format('open=%s (expected att-adv6-2)', open_att));
  END IF;
END $$;

-- =========================================================================
-- ADV-7: Legacy append_workout_log with empty-string date "" crashes on ::date
-- =========================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  err text := '';
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  BEGIN
    PERFORM public.append_workout_log(c1, '{"id": "empty-date-log", "date": "", "dayId": "d1", "exercises": []}'::jsonb);
  EXCEPTION WHEN OTHERS THEN
    err := SQLERRM;
  END;
  RESET ROLE;
  IF err = '' THEN
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('legacy-compat', 'PASS', 'append_workout_log handles empty-string date gracefully', 'ok');
  ELSE
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('legacy-compat', 'FAIL', 'append_workout_log crashes on empty-string date (regression vs legacy)', err);
  END IF;
END $$;

-- =========================================================================
-- ADV-8: Brand-new client empty client_records insert + 6 triggers
-- =========================================================================
DO $$
DECLARE
  cnew uuid := '66666666-6666-6666-6666-666666666666';
  rec jsonb;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', cnew, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  PERFORM public.watch_append_own_log('{
    "id": "brandnew-1", "date": "2026-12-30", "dayId": "d-new", "watchShared": true,
    "exercises": [{"name": "Pushup", "sets": [{"setNum": 1, "completedReps": 20}]}]
  }'::jsonb);
  RESET ROLE;
  SELECT data INTO rec FROM public.client_records WHERE profile_id = cnew;
  IF jsonb_array_length(rec->'workoutLogs') = 1 AND rec->'workoutLogs'->0->>'id' = 'brandnew-1' THEN
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('new-client-triggers', 'PASS', 'Empty client_records insert + 6 triggers succeeded', format('keys=%s', (SELECT array_agg(k) FROM jsonb_object_keys(rec) k)));
  ELSE
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('new-client-triggers', 'FAIL', 'Brand-new client insert failed or corrupted', coalesce(rec::text, 'NULL'));
  END IF;
END $$;

-- =========================================================================
-- ADV-9: Security: authenticated blocked from watch_open_attempt_id,
--        watch_mirror_legacy_set, and direct INSERT/UPDATE/DELETE on watch_live_sets
-- =========================================================================
DO $$
DECLARE
  c1 uuid := '11111111-1111-1111-1111-111111111111';
  blocked_open boolean := false;
  blocked_mirror boolean := false;
  blocked_ins boolean := false;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', c1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  BEGIN
    PERFORM public.watch_open_attempt_id(c1, '2026-12-30', 'd1');
  EXCEPTION WHEN insufficient_privilege THEN
    blocked_open := true;
  END;
  BEGIN
    PERFORM public.watch_mirror_legacy_set(c1, '2026-12-30', 'd1', 'p1', 'Bench', 1, 'reps', 10, now());
  EXCEPTION WHEN insufficient_privilege THEN
    blocked_mirror := true;
  END;
  BEGIN
    INSERT INTO public.watch_live_sets(client_id, log_date, day_id, exercise_name, set_num, attempt_id)
    VALUES (c1, '2026-12-30', 'd1', 'Bench', 99, 'direct-ins');
  EXCEPTION WHEN insufficient_privilege THEN
    blocked_ins := true;
  END;
  RESET ROLE;

  IF blocked_open AND blocked_mirror AND blocked_ins THEN
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('security', 'PASS', 'Internal SECURITY DEFINER helpers & direct writes blocked for authenticated', 'all 3 blocked');
  ELSE
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('security', 'FAIL', 'Privilege leak detected', format('blocked_open=%s blocked_mirror=%s blocked_ins=%s', blocked_open, blocked_mirror, blocked_ins));
  END IF;
END $$;

-- =========================================================================
-- ADV-10: Legacy behavior with NO watch attempt (must be identical to live)
-- =========================================================================
DO $$
DECLARE
  c2 uuid := '22222222-2222-2222-2222-222222222222';
  wls_cnt int;
  war_cnt int;
  saved_reps text;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', c2, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  PERFORM public.upsert_live_set(c2, '2026-12-25', 'day-leg', 'prog1', 'Row', 1, 'reps', 12, '2026-12-25T10:00:00Z');
  PERFORM public.append_workout_log(c2, '{"id": "leg-1", "date": "2026-12-25", "dayId": "day-leg", "exercises": [{"name": "Row", "sets": [{"setNum": 1, "completedReps": 12}]}]}'::jsonb);
  -- Deliberate replacement edit
  PERFORM public.append_workout_log(c2, '{"id": "leg-1", "date": "2026-12-25", "dayId": "day-leg", "exercises": [{"name": "Row", "sets": [{"setNum": 1, "completedReps": 15}]}]}'::jsonb);
  PERFORM public.end_live_logs(c2, '2026-12-25', 'day-leg');
  RESET ROLE;

  SELECT count(*) INTO wls_cnt FROM public.watch_live_sets WHERE client_id = c2;
  SELECT count(*) INTO war_cnt FROM public.watch_attempt_runs WHERE client_id = c2;
  SELECT l->'exercises'->0->'sets'->0->>'completedReps' INTO saved_reps
    FROM public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') l
   WHERE cr.profile_id = c2 AND l->>'id' = 'leg-1';

  IF wls_cnt = 0 AND war_cnt = 0 AND saved_reps = '15' THEN
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('legacy-no-watch', 'PASS', 'No-watch user gets pure legacy behavior with 0 watch rows', 'wls=0 war=0 reps=15');
  ELSE
    INSERT INTO _adv_results(category, status, test_name, detail)
    VALUES ('legacy-no-watch', 'FAIL', 'Legacy no-watch behavior diverged', format('wls=%s war=%s reps=%s', wls_cnt, war_cnt, saved_reps));
  END IF;
END $$;

SELECT id, category, status, test_name, detail FROM _adv_results ORDER BY id;
