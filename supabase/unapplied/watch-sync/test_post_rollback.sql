-- test_post_rollback_v4.sql (Hardened)
\set ON_ERROR_STOP on

create or replace function pg_temp.as_user(p_uid uuid, p_role text default 'authenticated')
returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_uid::text, ''), true);
  perform set_config('request.jwt.claim.role', p_role, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p_uid, 'role', p_role)::text, true);
end;
$$;

create or replace function pg_temp.assert_true(p_cond boolean, p_msg text)
returns void language plpgsql as $$
begin
  if not coalesce(p_cond, false) then
    raise exception 'ROLLBACK ASSERTION FAILED: %', p_msg;
  end if;
end;
$$;

do $$
declare
  v_owner       uuid := '10000000-0000-0000-0000-000000000001';
  v_coach_auth  uuid := '10000000-0000-0000-0000-000000000002';
  v_coach_other uuid := '10000000-0000-0000-0000-000000000003';
  v_client_a    uuid := '10000000-0000-0000-0000-000000000004';
  v_client_nw   uuid := '10000000-0000-0000-0000-000000000007';
  v_today       date := public.session_fee_today();
  v_cnt         int;
  v_blocked     boolean;
  v_run_id      uuid;
begin
  perform pg_temp.as_user(v_client_a);
  set local role authenticated;
  perform pg_temp.assert_true(public.watch_sync_capability() = false, 'RB1 capability is false');

  select count(*) into v_cnt from public.watch_attempts where client_id = v_client_a;
  perform pg_temp.assert_true(v_cnt >= 4, 'RB2a client retains all watch_attempts');

  perform pg_temp.as_user(v_coach_auth);
  select count(*) into v_cnt from public.watch_live_sets;
  perform pg_temp.assert_true(v_cnt = 0, 'RB2b coach sees 0 watch_live_sets after rollback');

  v_blocked := false;
  begin
    perform public.watch_upsert_coach_set(v_client_a, v_today, 'day-1', 'prog-1', 'Bench Press', 1, 'weight', 100, now(), 'att-morning', null, false);
  exception when insufficient_privilege then
    v_blocked := true;
  end;
  perform pg_temp.assert_true(v_blocked, 'RB3 watch RPC revoked after rollback');

  -- Silent preservation guard STILL active after rollback for coaches, clients, AND owners!
  perform pg_temp.as_user(v_coach_other);
  perform public.patch_client_record(v_client_a, '{"workoutLogs": []}'::jsonb);
  perform pg_temp.as_user(v_client_a);
  perform public.patch_client_record(v_client_a, '{"workoutLogs": []}'::jsonb);
  perform pg_temp.as_user(v_owner);
  perform public.patch_client_record(v_client_a, '{"workoutLogs": []}'::jsonb);
  reset role;
  select count(*) into v_cnt from public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') e
   where cr.profile_id = v_client_a and e->>'id' = 'att-morning';
  perform pg_temp.assert_true(v_cnt = 1, 'RB4a patch_client_record silently preserves retained Watch log after rollback (coach/client/owner)');

  -- append_workout_log tampering STILL rejected after rollback!
  perform pg_temp.as_user(v_coach_other);
  set local role authenticated;
  v_blocked := false;
  begin
    perform public.append_workout_log(v_client_a, jsonb_build_object('id', 'att-morning', 'date', v_today::text, 'dayId', 'day-1', 'exercises', '[]'::jsonb));
  exception when others then
    v_blocked := true;
  end;
  perform pg_temp.assert_true(v_blocked, 'RB4b append_workout_log still blocks Watch tampering after rollback');

  -- Non-owner coach calling start_live_day(..., 'owner', ...) is rejected after rollback (P2-3)!
  v_blocked := false;
  begin
    perform public.start_live_day(v_client_nw, v_today, 'day-rb-own', 'prog-1', 'owner', v_coach_other);
  exception when others then
    v_blocked := true;
  end;
  perform pg_temp.assert_true(v_blocked, 'RB4c non-owner coach blocked from p_role=owner after rollback');

  -- Ordinary 6-arg start_live_day + coach handoff + phone-only logging still works after rollback!
  perform pg_temp.as_user(v_coach_auth);
  v_run_id := public.start_live_day(v_client_nw, v_today, 'day-rb-handoff', 'prog-1', 'coach', v_coach_auth);
  perform pg_temp.as_user(v_coach_other);
  v_run_id := public.start_live_day(v_client_nw, v_today, 'day-rb-handoff', 'prog-1', 'coach', v_coach_other);
  perform pg_temp.assert_true(v_run_id is not null, 'RB5a no-Watch client coach handoff works identically after rollback');
  perform public.upsert_live_set(v_client_nw, v_today, 'day-rb-handoff', 'prog-1', 'Curl', 1, 'weight', 35, now());

  -- P2-2: rollback closed all open Watch attempts so no live_day_runs remain takeover-locked!
  reset role;
  select count(*) into v_cnt from public.watch_attempts where status = 'open';
  perform pg_temp.assert_true(v_cnt = 0, 'RB6 rollback closed all open watch_attempts (0 left open)');

  -- Client's own legitimate edit to a finished Watch log STILL works after rollback!
  perform pg_temp.as_user(v_client_a);
  set local role authenticated;
  perform public.append_workout_log(v_client_a, jsonb_build_object(
    'id', 'att-e2-meta', 'date', v_today::text, 'dayId', 'day-e2', 'programId', 'prog-1',
    'exercises', jsonb_build_array(jsonb_build_object(
      'name', 'DB Row', 'sets', jsonb_build_array(jsonb_build_object('setNum', 1, 'completedReps', 14, 'repsAt', '2026-12-30T10:25:00Z', 'completedWeight', 75))
    ))
  ));
  reset role;
  select count(*) into v_cnt from public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') e
   where cr.profile_id = v_client_a and e->>'id' = 'att-e2-meta'
     and (e->'exercises'->0->'sets'->0->>'completedReps')::int = 14
     and (e->>'durationMin')::int = 45;
  perform pg_temp.assert_true(v_cnt = 1, 'RB7 client legitimate edit to finished Watch log succeeds after rollback and preserves durationMin');

  raise notice 'POST_ROLLBACK_PASS';
end $$;
