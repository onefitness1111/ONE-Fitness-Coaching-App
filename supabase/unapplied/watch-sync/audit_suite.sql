
\set ON_ERROR_STOP on
\pset pager off

-- Seed test users (as superuser before switching to authenticated/anon)
DO $$
DECLARE
  v_client1 uuid := '11111111-1111-1111-1111-111111111111';
  v_client2 uuid := '22222222-2222-2222-2222-222222222222';
  v_coach   uuid := '33333333-3333-3333-3333-333333333333';
  v_owner   uuid := '44444444-4444-4444-4444-444444444444';
BEGIN
  INSERT INTO public.profiles (id, role) VALUES
    (v_client1, 'client'),
    (v_client2, 'client'),
    (v_coach,   'coach'),
    (v_owner,   'owner')
  ON CONFLICT DO NOTHING;
  INSERT INTO public.clients (profile_id) VALUES (v_client1), (v_client2)
  ON CONFLICT DO NOTHING;
END $$;

-- Helper to record test results
CREATE TEMP TABLE _audit_results (
  id serial primary key,
  area text not null,
  test_name text not null,
  status text not null,
  detail text
);
GRANT ALL ON TABLE _audit_results TO authenticated, anon;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA pg_temp TO authenticated, anon;

-- =========================================================================
-- 1. LEGACY APP CALLS (as authenticated client & coach)
-- =========================================================================
DO $$
DECLARE
  v_client1 uuid := '11111111-1111-1111-1111-111111111111';
  v_coach   uuid := '33333333-3333-3333-3333-333333333333';
  v_run1 uuid;
  v_run2 uuid;
  v_reps int;
  v_weight numeric;
  v_logs jsonb;
  v_ended int;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_client1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  v_run1 := public.start_live_day(v_client1, '2026-12-30', 'day-1', 'prog-1', 'client', null);
  PERFORM public.upsert_live_set(v_client1, '2026-12-30', 'day-1', 'prog-1', 'Bench Press', 1, 'reps', 10, '2026-12-30T10:00:00Z');
  PERFORM public.upsert_live_set(v_client1, '2026-12-30', 'day-1', 'prog-1', 'Bench Press', 1, 'weight', 135, '2026-12-30T10:00:00Z');
  -- Stale write ignored
  PERFORM public.upsert_live_set(v_client1, '2026-12-30', 'day-1', 'prog-1', 'Bench Press', 1, 'reps', 5, '2026-12-30T09:59:00Z');

  SELECT reps, weight INTO v_reps, v_weight FROM public.live_set_logs
   WHERE client_id = v_client1 AND log_date = '2026-12-30' AND day_id = 'day-1' AND exercise_name = 'Bench Press' AND set_num = 1;
  IF v_reps = 10 AND v_weight = 135 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('1.legacy', 'upsert_live_set + stale guard', 'PASS', 'reps=10 weight=135');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('1.legacy', 'upsert_live_set + stale guard', 'FAIL', format('got reps=%s weight=%s', v_reps, v_weight));
  END IF;

  -- Coach takes over open run (live_day_runs_open_uniq must not fail)
  RESET ROLE;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_coach, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  v_run2 := public.start_live_day(v_client1, '2026-12-30', 'day-1', 'prog-1', 'coach', v_coach);
  IF v_run2 = v_run1 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('1.legacy', 'start_live_day reuse open run', 'PASS', 'same run id');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('1.legacy', 'start_live_day reuse open run', 'FAIL', format('%s vs %s', v_run1, v_run2));
  END IF;

  -- append_workout_log insert + replace (with all 6 client_records triggers active)
  PERFORM public.append_workout_log(v_client1, '{"id":"legacy-1","dayId":"day-1","exercises":[{"name":"Bench Press","sets":[{"setNum":1,"completedReps":10}]}]}'::jsonb);
  PERFORM public.append_workout_log(v_client1, '{"id":"legacy-1","dayId":"day-1","exercises":[{"name":"Bench Press","sets":[{"setNum":1,"completedReps":12}]}]}'::jsonb);
  SELECT data->'workoutLogs' INTO v_logs FROM public.client_records WHERE profile_id = v_client1;
  IF jsonb_array_length(v_logs) = 1 AND (v_logs->0->'exercises'->0->'sets'->0->>'completedReps')::int = 12 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('1.legacy', 'append_workout_log + 6 triggers', 'PASS', 'replaced cleanly');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('1.legacy', 'append_workout_log + 6 triggers', 'FAIL', v_logs::text);
  END IF;

  -- end_live_logs
  PERFORM public.end_live_logs(v_client1, '2026-12-30', 'day-1');
  SELECT count(*) INTO v_ended FROM public.live_set_logs WHERE client_id = v_client1 AND log_date = '2026-12-30' AND day_id = 'day-1' AND ended_at IS NULL;
  IF v_ended = 0 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('1.legacy', 'end_live_logs closes rows', 'PASS', '0 open rows');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('1.legacy', 'end_live_logs closes rows', 'FAIL', format('%s still open', v_ended));
  END IF;
  RESET ROLE;
END $$;

-- =========================================================================
-- 2. TWO SAME-DAY ATTEMPTS + ENDED LEGACY CONTAMINATION + watch_open_attempt
-- =========================================================================
DO $$
DECLARE
  v_client1 uuid := '11111111-1111-1111-1111-111111111111';
  v_cnt int;
  v_r1 jsonb;
  v_r2 jsonb;
  v_open text;
  v_leaked int;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_client1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  -- Note: day-1 on 2026-12-30 ALREADY HAS AN ENDED legacy row (Bench Press set 1, reps=10, weight=135) from Test 1!
  -- Now start a brand-new Watch attempt on day-1 for 2026-12-30 logging Squat set 1:
  v_r1 := public.watch_upsert_own_set('2026-12-30', 'day-1', 'prog-1', 'Squat', 1, 'reps', 8, '2026-12-30T11:00:00Z', 'att-new-after-ended');
  SELECT count(*) INTO v_leaked FROM public.watch_live_sets
   WHERE client_id = v_client1 AND attempt_id = 'att-new-after-ended' AND exercise_name = 'Bench Press';
  IF v_leaked = 0 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('2.same-day', 'ended legacy rows NOT copied into new watch attempt', 'PASS', '0 leaked');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('2.same-day', 'ended legacy rows NOT copied into new watch attempt', 'DEFECT', format('DEFECT: %s ended legacy row(s) from earlier workout copied into new watch attempt!', v_leaked));
  END IF;

  -- Two separate watch attempts on a clean day-2
  v_r1 := public.watch_upsert_own_set('2026-12-30', 'day-2', 'prog-1', 'Row', 1, 'reps', 10, '2026-12-30T12:00:00Z', 'att-A');
  PERFORM public.end_live_logs(v_client1, '2026-12-30', 'day-2');
  -- Check watch_open_attempt after end_live_logs
  v_open := public.watch_open_attempt(v_client1, '2026-12-30', 'day-2');
  IF v_open IS NULL THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('2.same-day', 'watch_open_attempt clears after end_live_logs', 'PASS', 'null');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('2.same-day', 'watch_open_attempt clears after end_live_logs', 'DEFECT', format('DEFECT: watch_open_attempt still returns %s after end_live_logs!', v_open));
  END IF;

  v_r2 := public.watch_upsert_own_set('2026-12-30', 'day-2', 'prog-1', 'Row', 1, 'reps', 15, '2026-12-30T14:00:00Z', 'att-B');
  SELECT count(*) INTO v_cnt FROM public.watch_live_sets
   WHERE client_id = v_client1 AND log_date = '2026-12-30' AND day_id = 'day-2' AND exercise_name = 'Row' AND set_num = 1;
  IF v_cnt = 2 AND (v_r1->>'reps')::int = 10 AND (v_r2->>'reps')::int = 15 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('2.same-day', 'two watch attempts keep separate rows', 'PASS', '2 distinct attempt rows');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('2.same-day', 'two watch attempts keep separate rows', 'FAIL', format('cnt=%s', v_cnt));
  END IF;
  RESET ROLE;
END $$;

-- =========================================================================
-- 3. COACH-FIRST & WATCH-FIRST ORDERING (including legacy coach app)
-- =========================================================================
DO $$
DECLARE
  v_client1 uuid := '11111111-1111-1111-1111-111111111111';
  v_coach   uuid := '33333333-3333-3333-3333-333333333333';
  v_w numeric;
  v_legacy_cnt int;
  v_watch_reps int;
BEGIN
  -- 3a: Coach-first on legacy app, then Watch opens attempt on day-3
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_coach, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  PERFORM public.upsert_live_set(v_client1, '2026-12-30', 'day-3', 'prog-1', 'OHP', 1, 'reps', 8, '2026-12-30T15:00:00Z');
  PERFORM public.upsert_live_set(v_client1, '2026-12-30', 'day-3', 'prog-1', 'OHP', 1, 'weight', 95, '2026-12-30T15:00:01Z');
  RESET ROLE;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_client1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  PERFORM public.watch_upsert_own_set('2026-12-30', 'day-3', 'prog-1', 'OHP', 2, 'reps', 8, '2026-12-30T15:02:00Z', 'att-d3');
  SELECT weight INTO v_w FROM public.watch_live_sets
   WHERE client_id = v_client1 AND day_id = 'day-3' AND attempt_id = 'att-d3' AND exercise_name = 'OHP' AND set_num = 1;
  IF v_w = 95 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('3.ordering', 'coach-first legacy seeded into watch_live_sets', 'PASS', 'weight=95 seeded');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('3.ordering', 'coach-first legacy seeded into watch_live_sets', 'FAIL', format('got weight=%s', v_w));
  END IF;

  -- 3b: Watch-first on day-4, then coach on OLD app writes weight for SAME set via upsert_live_set
  PERFORM public.watch_upsert_own_set('2026-12-30', 'day-4', 'prog-1', 'Curl', 1, 'reps', 12, '2026-12-30T16:00:00Z', 'att-d4');
  RESET ROLE;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_coach, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  -- Does legacy coach see watch's Curl set 1 in live_set_logs?
  SELECT count(*) INTO v_legacy_cnt FROM public.live_set_logs
   WHERE client_id = v_client1 AND day_id = 'day-4' AND exercise_name = 'Curl' AND set_num = 1;
  -- Legacy coach logs weight=30 for Curl set 1
  PERFORM public.upsert_live_set(v_client1, '2026-12-30', 'day-4', 'prog-1', 'Curl', 1, 'weight', 30, '2026-12-30T16:01:00Z');
  RESET ROLE;

  -- Watch logs Curl set 2 (triggers seed query again)
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_client1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  PERFORM public.watch_upsert_own_set('2026-12-30', 'day-4', 'prog-1', 'Curl', 2, 'reps', 12, '2026-12-30T16:02:00Z', 'att-d4');
  SELECT weight INTO v_w FROM public.watch_live_sets
   WHERE client_id = v_client1 AND day_id = 'day-4' AND attempt_id = 'att-d4' AND exercise_name = 'Curl' AND set_num = 1;
  IF v_legacy_cnt >= 1 AND v_w = 30 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('3.ordering', 'watch-first + legacy coach sync', 'PASS', format('legacy_cnt=%s weight=%s', v_legacy_cnt, v_w));
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('3.ordering', 'watch-first + legacy coach sync', 'FAIL', format('legacy_cnt=%s weight=%s', v_legacy_cnt, v_w));
  END IF;

  -- 3c: Coach on NEW app calls watch_open_attempt + upsert_watch_live_set
  RESET ROLE;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_coach, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  PERFORM public.upsert_watch_live_set(v_client1, '2026-12-30', 'day-4', 'prog-1', 'Curl', 1, 'weight', 35, '2026-12-30T16:03:00Z', public.watch_open_attempt(v_client1, '2026-12-30', 'day-4'));
  SELECT reps, weight INTO v_watch_reps, v_w FROM public.watch_live_sets
   WHERE client_id = v_client1 AND day_id = 'day-4' AND attempt_id = 'att-d4' AND exercise_name = 'Curl' AND set_num = 1;
  IF v_watch_reps = 12 AND v_w = 35 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('3.ordering', 'new coach joins watch attempt via watch_open_attempt', 'PASS', 'reps=12 weight=35');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('3.ordering', 'new coach joins watch attempt via watch_open_attempt', 'FAIL', format('reps=%s weight=%s', v_watch_reps, v_w));
  END IF;
  RESET ROLE;
END $$;

-- =========================================================================
-- 4. STALE WRITES, 5. CLEARS VS ABSENT, 6. TIME & DISTANCE
-- =========================================================================
DO $$
DECLARE
  v_client1 uuid := '11111111-1111-1111-1111-111111111111';
  v_r jsonb;
  v_m jsonb;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_client1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  -- Stale + equal timestamp
  v_r := public.watch_upsert_own_set('2026-12-30', 'day-5', 'prog-1', 'Plank', 1, 'time', null, '2026-12-30T17:00:10Z', 'att-d5', '0:30', false);
  IF (v_r->>'applied')::boolean AND v_r->>'time_text' = '0:30' THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('6.time-dist', 'upsert time 0:30', 'PASS', 'time_text=0:30');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('6.time-dist', 'upsert time 0:30', 'FAIL', v_r::text);
  END IF;

  v_r := public.watch_upsert_own_set('2026-12-30', 'day-5', 'prog-1', 'Plank', 1, 'time', null, '2026-12-30T17:00:05Z', 'att-d5', '0:15', false);
  IF NOT (v_r->>'applied')::boolean AND v_r->>'time_text' = '0:30' AND (v_r->>'revision')::int = 1 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('4.stale', 'stale time write rejected', 'PASS', 'applied=false rev=1');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('4.stale', 'stale time write rejected', 'FAIL', v_r::text);
  END IF;

  -- Clear time & check return JSON for time_cleared
  v_r := public.watch_upsert_own_set('2026-12-30', 'day-5', 'prog-1', 'Plank', 1, 'time', null, '2026-12-30T17:00:20Z', 'att-d5', null, true);
  IF (v_r->>'applied')::boolean AND v_r->'time_text' = 'null'::jsonb AND (v_r ? 'time_cleared') THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('5.clears', 'time clear + time_cleared in return JSON', 'PASS', v_r::text);
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('5.clears', 'time clear + time_cleared in return JSON', 'DEFECT', format('DEFECT: time cleared in DB (time_text=%s) but return JSON omits time_cleared/distance_cleared! keys=%s', v_r->>'time_text', (SELECT jsonb_agg(k) FROM jsonb_object_keys(v_r) k)));
  END IF;

  -- Distance write
  v_r := public.watch_upsert_own_set('2026-12-30', 'day-5', 'prog-1', 'Run', 1, 'distance', null, '2026-12-30T17:01:00Z', 'att-d5', '1.5 mi', false);
  IF (v_r->>'applied')::boolean AND v_r->>'distance_text' = '1.5 mi' THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('6.time-dist', 'upsert distance 1.5 mi', 'PASS', 'distance_text=1.5 mi');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('6.time-dist', 'upsert distance 1.5 mi', 'FAIL', v_r::text);
  END IF;

  -- 5a: merge_workout_set absent field preserves old
  v_m := public.merge_workout_set(
    '{"setNum":1,"completedReps":10,"completedWeight":135,"setLoggedAt":"2026-12-30T10:00:00Z"}'::jsonb,
    '{"setNum":1,"completedReps":12,"setLoggedAt":"2026-12-30T10:01:00Z"}'::jsonb
  );
  IF (v_m->>'completedReps')::int = 12 AND (v_m->>'completedWeight')::int = 135 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('5.clears', 'merge_workout_set absent field preserves old', 'PASS', 'reps=12 weight=135');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('5.clears', 'merge_workout_set absent field preserves old', 'FAIL', v_m::text);
  END IF;

  -- 5b: merge_workout_set whole-set cleared=true
  v_m := public.merge_workout_set(
    '{"setNum":1,"completed":true,"completedReps":10,"completedWeight":135,"setLoggedAt":"2026-12-30T10:00:00Z"}'::jsonb,
    '{"setNum":1,"cleared":true,"completedReps":null,"completedWeight":null,"setLoggedAt":"2026-12-30T10:01:00Z"}'::jsonb
  );
  IF (v_m->>'completed')::boolean = false AND v_m->'completedReps' = 'null'::jsonb AND v_m->'completedWeight' = 'null'::jsonb THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('5.clears', 'merge_workout_set whole-set cleared=true', 'PASS', 'completed=false, fields null');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('5.clears', 'merge_workout_set whole-set cleared=true', 'FAIL', v_m::text);
  END IF;

  -- 5c: single-field clear (user clears ONLY weight to null while keeping reps=10, cleared=false)
  v_m := public.merge_workout_set(
    '{"setNum":1,"completed":true,"completedReps":10,"completedWeight":135,"setLoggedAt":"2026-12-30T10:00:00Z"}'::jsonb,
    '{"setNum":1,"completed":true,"completedReps":10,"completedWeight":null,"setLoggedAt":"2026-12-30T10:01:00Z"}'::jsonb
  );
  IF v_m->'completedWeight' = 'null'::jsonb THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('5.clears', 'merge_workout_set single-field clear', 'PASS', 'weight stayed null');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('5.clears', 'merge_workout_set single-field clear', 'DEFECT', format('DEFECT: single-field weight clear resurrected old weight=%s (merge_workout_set only supports whole-set cleared:true)', v_m->>'completedWeight'));
  END IF;

  -- 5d: per-field conflict (Device A reps at T2, Device B weight at T1 < T2)
  v_m := public.merge_workout_set(
    '{"setNum":1,"completedReps":10,"setLoggedAt":"2026-12-30T10:02:00Z"}'::jsonb,
    '{"setNum":1,"completedWeight":135,"setLoggedAt":"2026-12-30T10:01:00Z"}'::jsonb
  );
  IF (v_m->>'completedReps')::int = 10 AND (v_m->>'completedWeight')::int = 135 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('5.clears', 'merge_workout_set older-stamped orthogonal field preserved', 'PASS', 'both preserved');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('5.clears', 'merge_workout_set older-stamped orthogonal field preserved', 'DEFECT', format('DEFECT: older-stamped weight=135 dropped when old set had newer reps timestamp! got %s', v_m::text));
  END IF;

  RESET ROLE;
END $$;

-- =========================================================================
-- 7. MERGE BOTH ORDERS + PLACEHOLDERS + MISSING SETS
-- 8. REPEATED EXERCISES
-- 9. BOXING ROUNDS
-- 10. UNILATERAL FIELDS
-- 11. MIXED TIMESTAMPS
-- 13. LATER DELIBERATE EDITS
-- =========================================================================
DO $$
DECLARE
  v_client1 uuid := '11111111-1111-1111-1111-111111111111';
  v_phone jsonb;
  v_watch jsonb;
  v_m1 jsonb;
  v_m2 jsonb;
  v_rep_old jsonb;
  v_rep_new jsonb;
  v_rep_m jsonb;
  v_box jsonb;
  v_uni jsonb;
  v_ts jsonb;
  v_edit jsonb;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_client1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  -- 7: Phone has Set 1 filled + Set 2,3 empty placeholders; Watch has only Set 2 filled
  v_phone := '{"id":"w-merge-1","watchShared":true,"exercises":[{"name":"Squat","sets":[{"setNum":1,"completedReps":5,"completedWeight":225,"setLoggedAt":"2026-12-30T10:00:00Z"},{"setNum":2,"completedReps":null},{"setNum":3,"completedReps":null}]}]}'::jsonb;
  v_watch := '{"id":"w-merge-1","watchShared":true,"exercises":[{"name":"Squat","sets":[{"setNum":2,"completedReps":5,"completedWeight":235,"setLoggedAt":"2026-12-30T10:05:00Z"}]}]}'::jsonb;

  v_m1 := public.merge_workout_log(v_phone, v_watch);
  v_m2 := public.merge_workout_log(v_watch, v_phone);
  IF (SELECT count(*) FROM jsonb_array_elements(v_m1->'exercises'->0->'sets') s WHERE (s->>'setNum')::int = 1 AND (s->>'completedWeight')::int = 225) = 1
     AND (SELECT count(*) FROM jsonb_array_elements(v_m1->'exercises'->0->'sets') s WHERE (s->>'setNum')::int = 2 AND (s->>'completedWeight')::int = 235) = 1
     AND (SELECT count(*) FROM jsonb_array_elements(v_m2->'exercises'->0->'sets') s WHERE (s->>'setNum')::int = 1 AND (s->>'completedWeight')::int = 225) = 1
     AND (SELECT count(*) FROM jsonb_array_elements(v_m2->'exercises'->0->'sets') s WHERE (s->>'setNum')::int = 2 AND (s->>'completedWeight')::int = 235) = 1 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('7.merge-order', 'phone-first & watch-first with placeholders + missing sets', 'PASS', 'both orders keep Set1=225 and Set2=235');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('7.merge-order', 'phone-first & watch-first with placeholders + missing sets', 'FAIL', format('m1=%s | m2=%s', v_m1, v_m2));
  END IF;

  -- 7b: Unstamped placeholder vs unstamped real set (e.g. legacy phone save without setLoggedAt)
  v_m1 := public.merge_workout_set(
    '{"setNum":1,"completedReps":null,"completedWeight":null}'::jsonb,
    '{"setNum":1,"completedReps":10,"completedWeight":135}'::jsonb
  );
  IF (v_m1->>'completedReps')::int = 10 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('7.merge-order', 'unstamped placeholder vs unstamped filled set', 'PASS', 'kept filled');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('7.merge-order', 'unstamped placeholder vs unstamped filled set', 'DEFECT', format('DEFECT: unstamped filled set dropped in favor of unstamped empty placeholder! got %s', v_m1::text));
  END IF;

  -- 8: Repeated exercises (reordered so fallback loop sets used[i+1]=true, then index i hits it again!)
  v_rep_old := '{"id":"w-rep","watchShared":true,"exercises":[
    {"name":"Squat","sets":[{"setNum":1,"completedWeight":200,"setLoggedAt":"2026-12-30T10:00:00Z"}]},
    {"name":"Bench","sets":[{"setNum":1,"completedWeight":135,"setLoggedAt":"2026-12-30T10:01:00Z"}]},
    {"name":"Bench","sets":[{"setNum":1,"completedWeight":185,"setLoggedAt":"2026-12-30T10:02:00Z"}]}
  ]}'::jsonb;
  v_rep_new := '{"id":"w-rep","watchShared":true,"exercises":[
    {"name":"Bench","sets":[{"setNum":1,"completedReps":10,"setLoggedAt":"2026-12-30T10:03:00Z"}]},
    {"name":"Bench","sets":[{"setNum":1,"completedReps":5,"setLoggedAt":"2026-12-30T10:04:00Z"}]}
  ]}'::jsonb;
  -- Trace: i=0 (Bench) misses old[0] (Squat), fallback j=1 matches old[1] (Bench 135) & sets used[2]=true.
  -- Next i=1 (Bench): checks old[1].name = 'Bench' WITHOUT checking NOT used[2]!! Matches old[1] (Bench 135) AGAIN, leaving old[2] (Bench 185) unmatched and appended as a 3rd Bench!
  v_rep_m := public.merge_workout_log(v_rep_old, v_rep_new);
  IF jsonb_array_length(v_rep_m->'exercises') = 3
     AND (v_rep_m->'exercises'->0->'sets'->0->>'completedWeight')::int = 135
     AND (v_rep_m->'exercises'->1->'sets'->0->>'completedWeight')::int = 185 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('8.repeated-ex', 'reordered repeated exercise matching', 'PASS', 'matched distinct instances');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('8.repeated-ex', 'reordered repeated exercise matching', 'DEFECT', format('DEFECT: double-matched old[1] (missing NOT used[i+1] check)! ex_count=%s weights=[%s, %s]', jsonb_array_length(v_rep_m->'exercises'), v_rep_m->'exercises'->0->'sets'->0->>'completedWeight', v_rep_m->'exercises'->1->'sets'->0->>'completedWeight'));
  END IF;

  -- 9: Boxing rounds
  v_box := public.merge_workout_log(
    '{"id":"w-box","exercises":[{"name":"Heavy Bag","roundsCompleted":6,"sets":[]}]}'::jsonb,
    '{"id":"w-box","watchShared":true,"exercises":[{"name":"Heavy Bag","roundsCompleted":9,"sets":[]}]}'::jsonb
  );
  IF (v_box->'exercises'->0->>'roundsCompleted')::int = 9 AND NOT (v_box ? 'watchShared') THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('9.boxing', 'boxing roundsCompleted merge + watchShared stripped', 'PASS', 'rounds=9');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('9.boxing', 'boxing roundsCompleted merge + watchShared stripped', 'FAIL', v_box::text);
  END IF;

  -- 10: Unilateral fields
  v_uni := public.merge_workout_set(
    '{"setNum":1,"firstSideReps":10,"firstSideWeight":30,"firstSideTime":"0:30","setLoggedAt":"2026-12-30T10:00:00Z"}'::jsonb,
    '{"setNum":1,"otherSideReps":10,"otherSideWeight":30,"otherSideTime":"0:30","setLoggedAt":"2026-12-30T10:01:00Z"}'::jsonb
  );
  IF (v_uni->>'firstSideReps')::int = 10 AND (v_uni->>'otherSideReps')::int = 10
     AND (v_uni->>'firstSideWeight')::int = 30 AND (v_uni->>'otherSideWeight')::int = 30
     AND v_uni->>'firstSideTime' = '0:30' AND v_uni->>'otherSideTime' = '0:30' THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('10.unilateral', 'unilateral fields merged', 'PASS', 'both sides preserved');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('10.unilateral', 'unilateral fields merged', 'FAIL', v_uni::text);
  END IF;

  -- 11: Mixed timestamp formats
  v_ts := public.merge_workout_set(
    '{"setNum":1,"completedReps":8,"setLoggedAt":"2026-12-30T02:00:00.500-08:00"}'::jsonb,
    '{"setNum":1,"completedReps":12,"setLoggedAt":"2026-12-30T10:00:00.600123Z"}'::jsonb
  );
  IF (v_ts->>'completedReps')::int = 12 AND public.watch_parse_ts('not-a-date') IS NULL THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('11.timestamps', 'mixed tz + fractional seconds + invalid guard', 'PASS', 'newer fractional Z won over -08:00');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('11.timestamps', 'mixed tz + fractional seconds + invalid guard', 'FAIL', v_ts::text);
  END IF;

  -- 13: Later deliberate edit (watchShared omitted/false replaces log)
  PERFORM public.watch_append_own_log('{"id":"w-edit","watchShared":true,"exercises":[{"name":"Deadlift","sets":[{"setNum":1,"completedReps":5,"completedWeight":315,"setLoggedAt":"2026-12-30T10:00:00Z"}]}]}'::jsonb);
  v_edit := public.watch_append_own_log('{"id":"w-edit","exercises":[{"name":"Deadlift","sets":[{"setNum":1,"completedReps":3,"completedWeight":275,"setLoggedAt":"2026-12-30T09:00:00Z"}]}]}'::jsonb);
  IF (v_edit->'exercises'->0->'sets'->0->>'completedReps')::int = 3 AND (v_edit->'exercises'->0->'sets'->0->>'completedWeight')::int = 275 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('13.deliberate-edit', 'later non-watchShared edit replaces log', 'PASS', 'reps=3 weight=275');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('13.deliberate-edit', 'later non-watchShared edit replaces log', 'FAIL', v_edit::text);
  END IF;

  RESET ROLE;
END $$;

-- =========================================================================
-- 14. SECURITY (other client, coach on own-only RPCs, anon, exposed helpers)
-- =========================================================================
DO $$
DECLARE
  v_client1 uuid := '11111111-1111-1111-1111-111111111111';
  v_client2 uuid := '22222222-2222-2222-2222-222222222222';
  v_coach   uuid := '33333333-3333-3333-3333-333333333333';
  v_cnt int;
  v_blocked boolean;
  v_exposed text[];
BEGIN
  -- Other client cannot read/write client1's watch_live_sets or call RPCs for client1
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_client2, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  SELECT count(*) INTO v_cnt FROM public.watch_live_sets WHERE client_id = v_client1;
  IF v_cnt = 0 THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'other client RLS hides client1 watch_live_sets', 'PASS', '0 rows visible');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'other client RLS hides client1 watch_live_sets', 'FAIL', format('%s rows leaked!', v_cnt));
  END IF;

  v_blocked := false;
  BEGIN
    PERFORM public.upsert_watch_live_set(v_client1, '2026-12-30', 'day-1', 'prog-1', 'Hack', 1, 'reps', 99, now(), 'att-hack');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := true;
  END;
  INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'other client blocked from upsert_watch_live_set(client1)', CASE WHEN v_blocked THEN 'PASS' ELSE 'FAIL' END, CASE WHEN v_blocked THEN 'rejected' ELSE 'ALLOWED!' END);

  v_blocked := false;
  BEGIN
    PERFORM public.append_watch_workout_log(v_client1, '{"id":"hack"}'::jsonb);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := true;
  END;
  INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'other client blocked from append_watch_workout_log(client1)', CASE WHEN v_blocked THEN 'PASS' ELSE 'FAIL' END, CASE WHEN v_blocked THEN 'rejected' ELSE 'ALLOWED!' END);

  v_blocked := false;
  BEGIN
    PERFORM public.watch_open_attempt(v_client1, '2026-12-30', 'day-2');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := true;
  END;
  INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'other client blocked from watch_open_attempt(client1)', CASE WHEN v_blocked THEN 'PASS' ELSE 'FAIL' END, CASE WHEN v_blocked THEN 'rejected' ELSE 'ALLOWED!' END);

  -- Coach blocked from watch_upsert_own_set & watch_append_own_log
  RESET ROLE;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_coach, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  v_blocked := false;
  BEGIN
    PERFORM public.watch_upsert_own_set('2026-12-30', 'day-1', 'prog-1', 'Coach', 1, 'reps', 10, now(), 'att-c');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := true;
  END;
  INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'coach blocked from watch_upsert_own_set', CASE WHEN v_blocked THEN 'PASS' ELSE 'FAIL' END, CASE WHEN v_blocked THEN 'rejected' ELSE 'ALLOWED!' END);

  v_blocked := false;
  BEGIN
    PERFORM public.watch_append_own_log('{"id":"coach-own"}'::jsonb);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := true;
  END;
  INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'coach blocked from watch_append_own_log', CASE WHEN v_blocked THEN 'PASS' ELSE 'FAIL' END, CASE WHEN v_blocked THEN 'rejected' ELSE 'ALLOWED!' END);

  -- Anon blocked from main RPCs and tables
  RESET ROLE;
  PERFORM set_config('request.jwt.claims', '{"role":"anon"}'::text, true);
  SET LOCAL ROLE anon;

  v_blocked := false;
  BEGIN
    PERFORM public.watch_sync_capability();
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := true;
  END;
  INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'anon blocked from watch_sync_capability', CASE WHEN v_blocked THEN 'PASS' ELSE 'FAIL' END, CASE WHEN v_blocked THEN 'insufficient_privilege' ELSE 'ALLOWED!' END);

  v_blocked := false;
  BEGIN
    PERFORM 1 FROM public.watch_live_sets LIMIT 1;
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := true;
  END;
  INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'anon blocked from SELECT watch_live_sets', CASE WHEN v_blocked THEN 'PASS' ELSE 'FAIL' END, CASE WHEN v_blocked THEN 'insufficient_privilege' ELSE 'ALLOWED!' END);

  -- Check exposed helper functions callable by anon!
  RESET ROLE;
  SELECT array_agg(proname ORDER BY proname) INTO v_exposed
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND proname IN ('watch_parse_ts', 'watch_field_absent', 'merge_workout_set', 'merge_workout_log')
    AND has_function_privilege('anon', p.oid, 'EXECUTE');
  IF v_exposed IS NULL THEN
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'internal helper functions revoked from anon/public', 'PASS', 'none exposed');
  ELSE
    INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'internal helper functions revoked from anon/public', 'DEFECT', format('DEFECT: callable by anon/public via PostgREST RPC: %s', array_to_string(v_exposed, ', ')));
  END IF;

  -- Check watch_attempt_runs has RLS enabled with 0 policies (direct SELECT returns 0 even for owner)
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_client1, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  SELECT count(*) INTO v_cnt FROM public.watch_attempt_runs;
  INSERT INTO _audit_results(area, test_name, status, detail) VALUES ('14.security', 'watch_attempt_runs direct SELECT under RLS', 'INFO', format('authenticated sees %s rows directly (no RLS policy; access via watch_open_attempt SECURITY DEFINER)', v_cnt));
  RESET ROLE;
END $$;

SELECT id, area, status, test_name, detail FROM _audit_results ORDER BY id;
