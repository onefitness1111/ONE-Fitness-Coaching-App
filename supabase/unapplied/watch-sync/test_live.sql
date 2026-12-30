-- Local only. Loads the live-schema fixture, applies the additive migration,
-- and checks legacy calls, watch attempts, security, and rollback with data.
\set ON_ERROR_STOP on

\i real_live_schema.sql
\i apply.sql

insert into public.profiles(id, role) values
  ('11111111-1111-1111-1111-111111111111', 'client'),
  ('22222222-2222-2222-2222-222222222222', 'client'),
  ('33333333-3333-3333-3333-333333333333', 'coach');
insert into public.clients(profile_id) values
  ('11111111-1111-1111-1111-111111111111'),
  ('22222222-2222-2222-2222-222222222222');
insert into public.client_records(profile_id, data) values
  ('11111111-1111-1111-1111-111111111111', '{"workoutLogs":[]}'::jsonb),
  ('22222222-2222-2222-2222-222222222222', '{"workoutLogs":[]}'::jsonb);

-- Legacy app call as the signed-in client.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select public.upsert_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Bench', 1, 'reps', 8, '2026-12-30T12:00:00Z'
);
select public.start_live_day(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'client', null
);

-- Two same-day watch attempts stay separate.
select public.watch_upsert_own_set('2026-12-30', 'push', 'prog', 'Bench', 1, 'reps', 8, '2026-12-30T12:00:00.250Z', 'attempt-a', null, false);
select public.watch_upsert_own_set('2026-12-30', 'push', 'prog', 'Bench', 1, 'reps', 5, '2026-12-30T13:00:00Z', 'attempt-b', null, false);

-- A newer clear wins over an older value. An absent write does not clear.
select public.watch_upsert_own_set('2026-12-30', 'push', 'prog', 'Bench', 2, 'weight', 135, '2026-12-30T12:01:00Z', 'attempt-a', null, false);
select public.watch_upsert_own_set('2026-12-30', 'push', 'prog', 'Bench', 2, 'weight', null, '2026-12-30T12:02:00Z', 'attempt-a', null, true);
select public.watch_upsert_own_set('2026-12-30', 'push', 'prog', 'Bench', 2, 'reps', 8, '2026-12-30T12:01:30Z', 'attempt-a', null, false);
select public.watch_upsert_own_set('2026-12-30', 'push', 'prog', 'Bench', 2, 'reps', 3, '2026-12-30T11:00:00Z', 'attempt-a', null, false);

-- Coach logged on the legacy row before the watch attempt opened.
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select public.upsert_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'pull', 'prog', 'Row', 1, 'reps', 10, '2026-12-30T12:00:00Z'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select public.watch_upsert_own_set('2026-12-30', 'pull', 'prog', 'Row', 1, 'weight', 95, '2026-12-30T12:05:00Z', 'attempt-pull', null, false);
do $$
declare adopted int;
begin
  select reps into adopted from watch_live_sets where attempt_id = 'attempt-pull' and exercise_name = 'Row';
  if adopted <> 10 then raise exception 'coach legacy set was not adopted'; end if;
end $$;

-- Coach can edit the client's open watch attempt.
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select public.upsert_watch_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Bench', 1, 'weight', 140, '2026-12-30T12:03:00Z', 'attempt-a', null, false
);

-- Finish merge keeps both devices, then a later edit replaces.
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select public.watch_append_own_log(
  '{"id":"attempt-a","watchShared":true,"exercises":[{"name":"Bench","sets":[{"setNum":1,"completed":true,"completedReps":8,"setLoggedAt":"2026-12-30T12:00:00.250Z"}]}]}'::jsonb
);
select public.append_watch_workout_log(
  '11111111-1111-1111-1111-111111111111',
  '{"id":"attempt-a","watchShared":true,"exercises":[{"name":"Bench","sets":[{"setNum":1,"completed":false}]},{"name":"Curl","sets":[{"setNum":1,"completed":true,"completedReps":10,"setLoggedAt":"2026-12-30T12:04:00Z"}]}]}'::jsonb
);
select public.append_workout_log(
  '11111111-1111-1111-1111-111111111111',
  '{"id":"attempt-a","exercises":[{"name":"Bench","sets":[{"setNum":1,"completed":true,"completedReps":4}]}]}'::jsonb
);

-- Another client and anon cannot write this client's watch rows.
reset role;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
set role authenticated;
do $$
begin
  begin
    perform public.upsert_watch_live_set(
      '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Bench', 1, 'reps', 1, now(), 'attempt-a', null, false
    );
    raise exception 'other client was allowed';
  exception when others then
    if sqlerrm = 'other client was allowed' then raise; end if;
  end;
end $$;

reset role;
set role anon;
do $$
begin
  begin
    perform public.watch_sync_capability();
    raise exception 'anon was allowed';
  exception when insufficient_privilege then
    null;
  when others then
    if sqlerrm = 'anon was allowed' then raise; end if;
  end;
end $$;

reset role;
do $$
declare
  a int;
  b int;
  cleared boolean;
  stale int;
  bench int;
  curl int;
  edited int;
  legacy int;
begin
  select reps into a from watch_live_sets where attempt_id = 'attempt-a' and set_num = 1 and exercise_name = 'Bench';
  select reps into b from watch_live_sets where attempt_id = 'attempt-b' and set_num = 1;
  select weight_cleared into cleared from watch_live_sets where attempt_id = 'attempt-a' and set_num = 2;
  select reps into stale from watch_live_sets where attempt_id = 'attempt-a' and set_num = 2;
  select (s->>'completedReps')::int into bench
    from client_records, jsonb_array_elements(data->'workoutLogs') log, jsonb_array_elements(log->'exercises') ex, jsonb_array_elements(ex->'sets') s
   where profile_id = '11111111-1111-1111-1111-111111111111' and log->>'id' = 'attempt-a' and ex->>'name' = 'Bench';
  select reps into legacy from live_set_logs where exercise_name = 'Bench' and set_num = 1;
  if a <> 8 then raise exception 'attempt a lost its set'; end if;
  if b <> 5 then raise exception 'attempt b collided'; end if;
  if cleared is not true then raise exception 'clear was not stored'; end if;
  if stale <> 8 then raise exception 'stale reps applied'; end if;
  if bench <> 4 then raise exception 'later edit did not replace'; end if;
  if legacy is null then raise exception 'legacy mirror missing'; end if;
end $$;

-- Client-emitted clear JSON keeps reps and clears weight.
do $$
declare merged jsonb;
begin
  merged := public.merge_workout_set(
    '{"setNum":1,"completed":true,"completedReps":8,"repsAt":"2026-12-30T12:00:00Z","setLoggedAt":"2026-12-30T12:00:00Z"}'::jsonb,
    '{"setNum":1,"completed":true,"completedReps":8,"completedWeight":null,"repsAt":"2026-12-30T12:00:00Z","clearedFields":["completedWeight"],"setLoggedAt":"2026-12-30T12:01:00Z"}'::jsonb
  );
  if (merged->>'completedReps')::int <> 8 or merged->'completedWeight' <> 'null'::jsonb then
    raise exception 'client clear JSON did not merge';
  end if;
end $$;

-- Rollback keeps legacy data.
insert into public.live_set_logs(client_id, log_date, day_id, exercise_name, set_num, reps, updated_at)
values ('11111111-1111-1111-1111-111111111111', '2026-12-29', 'push', 'Row', 1, 9, now());
\i rollback.sql
do $$
declare kept int;
begin
  select reps into kept from live_set_logs where exercise_name = 'Row' and log_date = '2026-12-29';
  if kept <> 9 then raise exception 'rollback deleted a legacy row'; end if;
  if to_regclass('public.watch_live_sets') is null then raise exception 'rollback dropped in-progress watch rows'; end if;
  if public.watch_sync_capability() then raise exception 'rollback left watch sync enabled'; end if;
end $$;

select 'watch-sync live fixture checks passed' as result;
