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
    raise exception 'V10 ASSERTION FAILED: %', p_msg;
  end if;
end;
$$;

do $$
declare
  v_owner    uuid := '70000000-0000-0000-0000-000000000001';
  v_coach_a  uuid := '70000000-0000-0000-0000-000000000002';
  v_client_a uuid := '70000000-0000-0000-0000-000000000003';
  v_today    date := public.session_fee_today();
  v_err      text := 'OK';
  v_wt       text;
begin
  insert into auth.users (id) values (v_owner), (v_coach_a), (v_client_a);
  insert into public.profiles (id, role) values (v_owner, 'owner'), (v_coach_a, 'coach'), (v_client_a, 'client');
  insert into public.trainers (profile_id) values (v_owner), (v_coach_a);
  insert into public.clients (profile_id) values (v_client_a);
  insert into public.client_records (profile_id, data) values (v_client_a, '{}'::jsonb);

  perform pg_temp.as_user(v_coach_a);
  set local role authenticated;
  perform public.start_live_day(v_client_a, v_today, 'day-cs', 'prog-1', 'coach', v_coach_a, null);
  perform pg_temp.as_user(v_client_a);
  perform public.watch_start_attempt(v_client_a, v_today, 'day-cs', 'prog-1', 'att-cs', now());
  perform public.watch_append_own_log(jsonb_build_object(
    'id', 'att-cs', 'date', v_today::text, 'dayId', 'day-cs', 'programId', 'prog-1',
    'exercises', jsonb_build_array(jsonb_build_object(
      'name', 'Bench Press',
      'sets', jsonb_build_array(jsonb_build_object(
        'setNum', 1, 'completedReps', 10, 'completedWeight', 135, 'completed', true,
        'weightAt', (now() - interval '180 days')::text
      ))
    ))
  ));
  reset role;
  update public.watch_attempts
     set started_at = now() - interval '180 days',
         last_activity_at = now() - interval '180 days',
         expires_at = now() - interval '179 days',
         finished_at = now() - interval '180 days',
         updated_at = now() - interval '180 days'
   where attempt_id = 'att-cs';

  perform pg_temp.as_user(v_coach_a);
  set local role authenticated;
  begin
    perform public.append_workout_log(v_client_a, jsonb_build_object(
      'id', 'att-cs', 'date', v_today::text, 'dayId', 'day-cs', 'programId', 'prog-1',
      'watchShared', true, 'exercises', jsonb_build_array(jsonb_build_object(
        'name', 'Bench Press',
        'sets', jsonb_build_array(jsonb_build_object('setNum', 1, 'completedWeight', 999, 'weightAt', now()::text))
      ))
    ));
  exception when others then
    v_err := SQLSTATE || ': ' || SQLERRM;
  end;
  reset role;
  select data->'workoutLogs'->0->'exercises'->0->'sets'->0->>'completedWeight' into v_wt
    from public.client_records where profile_id = v_client_a;
  perform pg_temp.assert_true(v_err <> 'OK', 'bound coach cannot rewrite a 6-month-old watch log while sync is on');
  perform pg_temp.assert_true(v_wt = '135', '6-month-old watch log weight stays 135');

  raise notice 'POC_V10_PASS';
end $$;
