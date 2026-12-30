-- Regression tests for the independent backend PoCs.
\set ON_ERROR_STOP on

create or replace function pg_temp.as_user(p_uid uuid, p_role text default 'authenticated')
returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_uid::text, ''), true);
  perform set_config('request.jwt.claim.role', p_role, true);
  perform set_config('request.jwt.claims',
    case when p_uid is null then jsonb_build_object('role', p_role)::text
         else jsonb_build_object('sub', p_uid, 'role', p_role)::text end,
    true);
end;
$$;

create or replace function pg_temp.assert_true(p_cond boolean, p_msg text)
returns void language plpgsql as $$
begin
  if not coalesce(p_cond, false) then
    raise exception 'POC ASSERTION FAILED: %', p_msg;
  end if;
end;
$$;

do $$
declare
  v_owner       uuid := '50000000-0000-0000-0000-000000000001';
  v_coach_auth  uuid := '50000000-0000-0000-0000-000000000002';
  v_coach_rogue uuid := '50000000-0000-0000-0000-000000000003';
  v_client_a    uuid := '50000000-0000-0000-0000-000000000004';
  v_today       date := public.session_fee_today();
  v_slot        int  := extract(hour from (now() at time zone 'America/Los_Angeles'))::int * 60
                      + extract(minute from (now() at time zone 'America/Los_Angeles'))::int;
  v_log         jsonb;
  v_res         jsonb;
  v_cnt         int;
  v_wt          numeric;
begin
  insert into auth.users (id) values (v_owner), (v_coach_auth), (v_coach_rogue), (v_client_a);
  insert into public.profiles (id, role) values (v_owner, 'owner'), (v_coach_auth, 'coach'), (v_coach_rogue, 'coach'), (v_client_a, 'client');
  insert into public.trainers (profile_id) values (v_owner), (v_coach_auth), (v_coach_rogue);
  insert into public.clients (profile_id) values (v_client_a);
  insert into public.client_records (profile_id, data) values (v_client_a, '{}'::jsonb);

  perform pg_temp.as_user(v_client_a);
  set local role authenticated;
  perform public.watch_upsert_own_set(v_today, 'day-clr', 'prog-1', 'Bench Press', 1, 'weight', 185, now() - interval '1 minute', 'att-clr', null, false);
  v_log := public.watch_append_own_log(jsonb_build_object(
    'id', 'att-clr', 'date', v_today::text, 'dayId', 'day-clr', 'programId', 'prog-1',
    'exercises', jsonb_build_array(jsonb_build_object(
      'name', 'Bench Press',
      'sets', jsonb_build_array(jsonb_build_object(
        'setNum', 1, 'completedReps', 8, 'completedWeight', null,
        'weightAt', (now() + interval '10 seconds')::text,
        'clearedFields', jsonb_build_array('completedWeight'),
        'completed', false
      ))
    ))
  ));
  perform pg_temp.assert_true(v_log->'exercises'->0->'sets'->0->>'completedWeight' is null, 'POC1 clear stays cleared');
  perform pg_temp.assert_true(coalesce((v_log->'exercises'->0->'sets'->0->>'completed')::boolean, false) = false, 'POC1 completed stays false');

  perform pg_temp.as_user(v_coach_rogue);
  perform public.upsert_live_set(v_client_a, v_today, 'day-inj', 'prog-OTHER', 'Bench Press', 1, 'weight', 999, now());
  perform pg_temp.as_user(v_client_a);
  perform public.watch_start_attempt(v_client_a, v_today, 'day-inj', 'prog-1', 'att-priv-inj', now());
  select weight into v_wt from public.watch_live_sets where attempt_id = 'att-priv-inj' and exercise_name = 'Bench Press' and set_num = 1;
  perform pg_temp.assert_true(v_wt is null, 'POC2 rogue legacy set is not imported into a private watch attempt');

  perform pg_temp.as_user(v_client_a);
  perform public.watch_start_attempt(v_client_a, v_today, 'day-idle-bk', 'prog-1', 'att-idle-8am', now());
  reset role;
  update public.watch_attempts
     set started_at = now() - interval '2 hours',
         last_activity_at = now() - interval '2 hours',
         expires_at = now() + interval '1 hour'
   where attempt_id = 'att-idle-8am';
  insert into public.bookings (client_id, trainer_id, date, slot_min, session_type, duration_min, created_at)
  values (v_client_a, v_coach_auth, v_today, greatest(0, v_slot - 5), '1on1', 60, now() - interval '3 hours');

  perform pg_temp.as_user(v_client_a);
  set local role authenticated;
  v_res := public.watch_start_attempt(v_client_a, v_today, 'day-idle-bk', 'prog-1', null, now());
  perform pg_temp.assert_true(v_res->>'attempt_id' <> 'att-idle-8am', 'POC3 idle unbound attempt is not rejoined when a booking is active');
  perform pg_temp.as_user(v_coach_auth);
  select count(*) into v_cnt from public.watch_attempts where attempt_id = (v_res->>'attempt_id');
  perform pg_temp.assert_true(v_cnt = 1, 'POC3 booked coach can see the fresh bound attempt');

  perform pg_temp.as_user(v_client_a);
  perform public.start_live_day(v_client_a, v_today, 'day-guc', 'prog-1', 'client', null);
  perform public.watch_start_attempt(v_client_a, v_today, 'day-guc', 'prog-1', 'att-guc', now());
  perform set_config('watch.explicit_end', 'on', true);
  update public.live_day_runs set ended_at = now() where client_id = v_client_a and day_id = 'day-guc' and ended_at is null;
  select count(*) into v_cnt from public.live_day_runs where client_id = v_client_a and day_id = 'day-guc' and ended_at is null;
  perform pg_temp.assert_true(v_cnt = 1, 'POC5 forged watch.explicit_end cannot close a watch-protected run');

  raise notice 'POC_REGRESSION_PASS';
end $$;
