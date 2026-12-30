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
    raise exception 'V9 ASSERTION FAILED: %', p_msg;
  end if;
end;
$$;

do $$
declare
  v_owner    uuid := '60000000-0000-0000-0000-000000000001';
  v_coach_a  uuid := '60000000-0000-0000-0000-000000000002';
  v_coach_b  uuid := '60000000-0000-0000-0000-000000000003';
  v_client_a uuid := '60000000-0000-0000-0000-000000000004';
  v_today    date := public.session_fee_today();
  v_slot     int  := extract(hour from (now() at time zone 'America/Los_Angeles'))::int * 60
                   + extract(minute from (now() at time zone 'America/Los_Angeles'))::int;
  v_status   text;
  v_run_b    uuid;
  v_att_run  uuid;
  v_coach_a_err text := 'OK';
begin
  insert into auth.users (id) values (v_owner), (v_coach_a), (v_coach_b), (v_client_a);
  insert into public.profiles (id, role) values (v_owner, 'owner'), (v_coach_a, 'coach'), (v_coach_b, 'coach'), (v_client_a, 'client');
  insert into public.trainers (profile_id) values (v_owner), (v_coach_a), (v_coach_b);
  insert into public.clients (profile_id) values (v_client_a);
  insert into public.client_records (profile_id, data) values (v_client_a, '{}'::jsonb);

  perform pg_temp.as_user(v_client_a);
  set local role authenticated;
  perform public.watch_start_attempt(v_client_a, v_today, 'day-priv', 'prog-1', 'att-priv-live', now());
  perform pg_temp.as_user(v_owner);
  perform public.end_open_live_days(v_client_a);
  reset role;
  select status into v_status from public.watch_attempts where attempt_id = 'att-priv-live';
  perform pg_temp.assert_true(v_status = 'open', 'owner end_open_live_days leaves the private watch attempt open');

  insert into public.bookings (client_id, trainer_id, date, slot_min, session_type, duration_min, created_at)
  values (v_client_a, v_coach_a, v_today, greatest(0, v_slot - 5), '1on1', 60, now() - interval '2 hours');

  perform pg_temp.as_user(v_client_a);
  set local role authenticated;
  perform public.watch_end_attempt('att-priv-live');
  perform public.watch_start_attempt(v_client_a, v_today, 'day-bk', 'prog-1', 'att-bk', now());
  perform pg_temp.as_user(v_coach_b);
  begin
    v_run_b := public.start_live_day(v_client_a, v_today, 'day-bk', 'prog-1', 'coach', v_coach_b, null);
  exception when others then
    v_run_b := null;
  end;
  reset role;
  select live_run_id into v_att_run from public.watch_attempts where attempt_id = 'att-bk';
  perform pg_temp.assert_true(v_att_run is distinct from v_run_b, 'unrelated coach does not take the booked attempt live_run_id');
  perform pg_temp.as_user(v_coach_a);
  set local role authenticated;
  begin
    perform public.start_live_day(v_client_a, v_today, 'day-bk', 'prog-1', 'coach', v_coach_a, null);
  exception when others then
    v_coach_a_err := SQLSTATE || ': ' || SQLERRM;
  end;
  perform pg_temp.assert_true(v_coach_a_err = 'OK', 'booked coach can still start the session');

  raise notice 'POC_V9_PASS';
end $$;
