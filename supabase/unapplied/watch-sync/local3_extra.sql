-- Extra checks for the third audit. Local only.
\set ON_ERROR_STOP on

insert into public.profiles(id, role) values
  ('11111111-1111-1111-1111-111111111111', 'client'),
  ('33333333-3333-3333-3333-333333333333', 'coach'),
  ('44444444-4444-4444-4444-444444444444', 'owner')
on conflict do nothing;
insert into public.clients(profile_id) values ('11111111-1111-1111-1111-111111111111')
on conflict do nothing;

-- Stale coach live run from yesterday must not expose today's solo watch workout.
insert into public.live_day_runs(client_id, log_date, day_id, program_id, started_by, started_role, started_at)
values (
  '11111111-1111-1111-1111-111111111111',
  (now() at time zone 'America/Los_Angeles')::date,
  'day-stale-coach',
  'prog1',
  '33333333-3333-3333-3333-333333333333',
  'coach',
  now() - interval '2 days'
);
do $$
begin
  if public.watch_session_active(
    '11111111-1111-1111-1111-111111111111',
    (now() at time zone 'America/Los_Angeles')::date,
    'day-stale-coach'
  ) then
    raise exception 'stale coach live run stayed active';
  end if;
end $$;
delete from public.live_day_runs where day_id = 'day-stale-coach';

-- late-cancel is not an active booking.
insert into public.bookings(client_id, trainer_id, date, slot_min, duration_min, session_type, attendance_status)
values (
  '11111111-1111-1111-1111-111111111111',
  '33333333-3333-3333-3333-333333333333',
  (now() at time zone 'America/Los_Angeles')::date,
  extract(hour from now() at time zone 'America/Los_Angeles')::int * 60
    + extract(minute from now() at time zone 'America/Los_Angeles')::int,
  60,
  'semi-private',
  'late-cancel'
);
do $$
begin
  if public.watch_session_active(
    '11111111-1111-1111-1111-111111111111',
    (now() at time zone 'America/Los_Angeles')::date,
    'day-late'
  ) then
    raise exception 'late-cancel booking counted as an active session';
  end if;
end $$;
delete from public.bookings where attendance_status = 'late-cancel';

-- A second workout must not merge into the first finished attempt.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select public.watch_upsert_own_set(current_date, 'day-second', 'prog1', 'Bench', 1, 'reps', 8, now(), 'att-first');
select public.watch_append_own_log('{"id":"att-first","date":"2026-12-30","dayId":"day-second","watchShared":true,"exercises":[{"name":"Bench","sets":[{"setNum":1,"completedReps":8}]}]}'::jsonb);
select public.watch_upsert_own_set(current_date, 'day-second', 'prog1', 'Bench', 1, 'reps', 5, now(), 'att-second');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select public.append_workout_log(
  '11111111-1111-1111-1111-111111111111',
  '{"id":"coach-second","date":"2026-12-30","dayId":"day-second","exercises":[{"name":"Bench","sets":[{"setNum":2,"completedReps":4}]}]}'::jsonb
);
reset role;
do $$
declare first_sets int; second_logs int;
begin
  select jsonb_array_length(l->'exercises'->0->'sets') into first_sets
    from public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') l
   where cr.profile_id = '11111111-1111-1111-1111-111111111111' and l->>'id' = 'att-first';
  select count(*) into second_logs
    from public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') l
   where cr.profile_id = '11111111-1111-1111-1111-111111111111' and l->>'dayId' = 'day-second';
  -- Outside a session the coach save stays a separate legacy log. It must not
  -- rewrite the finished first attempt, and the open second attempt stays open.
  if first_sets <> 1 then
    raise exception 'second workout was merged into the first';
  end if;
  if not exists (select 1 from public.watch_attempts where attempt_id = 'att-second' and status = 'open') then
    raise exception 'second attempt was closed by the first finish match';
  end if;
end $$;

-- watch_lock is not callable by anon or authenticated, and a client write still works.
do $$
begin
  if has_function_privilege('anon', 'public.watch_lock(uuid)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.watch_lock(uuid)', 'EXECUTE') then
    raise exception 'watch_lock is still executable by a client role';
  end if;
end $$;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select public.watch_upsert_own_set(current_date, 'day-lock', 'prog1', 'Row', 1, 'reps', 9, now(), 'att-lock');
reset role;

select 'local3 extra checks passed' as result;
