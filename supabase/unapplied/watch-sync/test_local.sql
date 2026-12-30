-- Local only. Synthetic ids. Do not run against a hosted project.
\set ON_ERROR_STOP on

do $$ begin create role anon; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
do $$ begin create role service_role; exception when duplicate_object then null; end $$;
create extension if not exists pgcrypto;
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key);
create or replace function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('test.uid', true), '')::uuid
$$;
create or replace function public.is_owner() returns boolean language sql stable as $$ select false $$;
create or replace function public.coach_works_with_client(uuid) returns boolean language sql stable as $$ select false $$;

drop table if exists public.live_set_logs cascade;
drop table if exists public.client_records cascade;
drop table if exists public.profiles cascade;
create table public.profiles (id uuid primary key);
create table public.client_records (
  profile_id uuid primary key references public.profiles(id),
  data jsonb not null default '{}'::jsonb
);
create table if not exists public.live_day_runs (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null,
  log_date date not null,
  day_id text not null,
  program_id text,
  started_by uuid,
  started_role text,
  trainer_id uuid,
  ended_at timestamptz
);
create table public.live_set_logs (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.profiles(id) on delete cascade,
  log_date date not null,
  day_id text not null,
  program_id text,
  exercise_name text not null,
  set_num integer not null,
  reps integer,
  reps_at timestamptz,
  reps_by uuid,
  weight numeric,
  weight_at timestamptz,
  weight_by uuid,
  updated_at timestamptz not null default now(),
  ended_at timestamptz,
  attempt_id text,
  unique (client_id, log_date, day_id, exercise_name, set_num)
);

create or replace function public.upsert_live_set(
  p_client uuid, p_date date, p_day text, p_program text, p_exercise text,
  p_set integer, p_field text, p_value numeric, p_at timestamptz
) returns void language plpgsql as $$
begin
  insert into public.live_set_logs (client_id, log_date, day_id, program_id, exercise_name, set_num)
  values (p_client, p_date, p_day, p_program, p_exercise, p_set)
  on conflict (client_id, log_date, day_id, exercise_name, set_num) do nothing;
  if p_field = 'reps' then
    update public.live_set_logs set reps = p_value::int, reps_at = p_at
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and (reps_at is null or reps_at < p_at);
  else
    update public.live_set_logs set weight = p_value, weight_at = p_at
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and (weight_at is null or weight_at < p_at);
  end if;
end;
$$;

create or replace function public.append_workout_log(p_client uuid, p_entry jsonb)
returns void language plpgsql as $$
declare
  row_data jsonb;
  logs jsonb;
  entry_id text;
  i int;
  found boolean := false;
begin
  select data into row_data from public.client_records where profile_id = p_client for update;
  logs := coalesce(row_data->'workoutLogs', '[]'::jsonb);
  entry_id := p_entry->>'id';
  for i in 0 .. jsonb_array_length(logs) - 1 loop
    if logs->i->>'id' = entry_id then
      logs := jsonb_set(logs, array[i::text], p_entry);
      found := true;
      exit;
    end if;
  end loop;
  if not found then logs := logs || jsonb_build_array(p_entry); end if;
  update public.client_records set data = jsonb_set(coalesce(row_data, '{}'::jsonb), '{workoutLogs}', logs, true)
   where profile_id = p_client;
end;
$$;

\i apply.sql

insert into public.profiles(id) values ('11111111-1111-1111-1111-111111111111');
insert into public.client_records(profile_id, data) values ('11111111-1111-1111-1111-111111111111', '{"workoutLogs":[]}');
select set_config('test.uid', '11111111-1111-1111-1111-111111111111', false);

-- Old caller omits the new arguments.
select public.upsert_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Bench', 1, 'reps', 8, '2026-12-30T10:00:00Z'
);

-- Two attempts on the same day stay separate.
select public.upsert_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Bench', 1, 'reps', 6, '2026-12-30T11:00:00Z', 'attempt-a', null
);
select public.upsert_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Bench', 1, 'reps', 5, '2026-12-30T11:00:01Z', 'attempt-b', null
);

-- Newer timestamp wins. Older write does not replace it.
select public.upsert_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Bench', 1, 'weight', 155, '2026-12-30T12:00:00Z', 'attempt-a', null
);
select public.upsert_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Bench', 1, 'weight', 100, '2026-12-30T11:59:00Z', 'attempt-a', null
);

-- Explicit clear.
select public.upsert_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Bench', 1, 'reps', null, '2026-12-30T12:01:00Z', 'attempt-a', null
);

-- Time field.
select public.upsert_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Plank', 1, 'time', null, '2026-12-30T12:02:00Z', 'attempt-a', '0:30'
);

do $$
declare
  legacy int;
  a int;
  b int;
  w numeric;
  cleared int;
  timed text;
begin
  select reps into legacy from live_set_logs where attempt_id is null and exercise_name = 'Bench';
  select reps into a from live_set_logs where attempt_id = 'attempt-a' and exercise_name = 'Bench';
  select reps into b from live_set_logs where attempt_id = 'attempt-b' and exercise_name = 'Bench';
  select weight into w from live_set_logs where attempt_id = 'attempt-a' and exercise_name = 'Bench';
  select reps into cleared from live_set_logs where attempt_id = 'attempt-a' and exercise_name = 'Bench';
  select time_text into timed from live_set_logs where attempt_id = 'attempt-a' and exercise_name = 'Plank';
  if legacy <> 8 then raise exception 'legacy caller failed'; end if;
  if a is not null then raise exception 'clear failed'; end if;
  if b <> 5 then raise exception 'second attempt collided'; end if;
  if w <> 155 then raise exception 'stale weight won'; end if;
  if timed <> '0:30' then raise exception 'time field failed'; end if;
end $$;

-- Two saves of the same workout id keep the newer set.
select public.append_workout_log(
  '11111111-1111-1111-1111-111111111111',
  '{"id":"attempt-a","exercises":[{"name":"Bench","sets":[{"setNum":1,"completed":true,"completedReps":8,"setLoggedAt":"2026-12-30T12:00:00Z"}]}]}'::jsonb
);
select public.append_workout_log(
  '11111111-1111-1111-1111-111111111111',
  '{"id":"attempt-a","loggedAt":"2026-12-30T12:04:00Z","exercises":[{"name":"Bench","sets":[{"setNum":1,"completed":true,"completedReps":6,"setLoggedAt":"2026-12-30T11:00:00Z"},{"setNum":2,"completed":true,"completedReps":7,"setLoggedAt":"2026-12-30T12:05:00Z"}]}]}'::jsonb
);

-- A later coach save that omits set 2 deletes it.
select public.append_workout_log(
  '11111111-1111-1111-1111-111111111111',
  '{"id":"attempt-a","loggedAt":"2026-12-30T13:00:00Z","exercises":[{"name":"Bench","sets":[{"setNum":1,"completed":true,"completedReps":8,"setLoggedAt":"2026-12-30T12:00:00Z"}]}]}'::jsonb
);

do $$
declare
  reps1 int;
  reps2 int;
begin
  select (data->'workoutLogs'->0->'exercises'->0->'sets'->0->>'completedReps')::int into reps1
    from client_records;
  select (s->>'completedReps')::int into reps2
    from client_records, jsonb_array_elements(data->'workoutLogs'->0->'exercises'->0->'sets') s
   where s->>'setNum' = '2';
  if reps1 <> 8 then raise exception 'older set replaced newer set'; end if;
  if reps2 is not null then raise exception 'coach deletion was undone'; end if;
end $$;

-- Old workout log without set timestamps still replaces.
select public.append_workout_log(
  '11111111-1111-1111-1111-111111111111',
  '{"id":"legacy","exercises":[{"name":"Bench","sets":[{"setNum":1,"completedReps":8}]}]}'::jsonb
);
select public.append_workout_log(
  '11111111-1111-1111-1111-111111111111',
  '{"id":"legacy","exercises":[{"name":"Bench","sets":[{"setNum":1,"completedReps":4}]}]}'::jsonb
);

do $$
declare
  reps int;
begin
  select (log->'exercises'->0->'sets'->0->>'completedReps')::int into reps
    from client_records, jsonb_array_elements(data->'workoutLogs') log
   where log->>'id' = 'legacy';
  if reps <> 4 then raise exception 'legacy replace failed'; end if;
end $$;

\i rollback.sql

-- After rollback the original 9-argument function works again.
select public.upsert_live_set(
  '11111111-1111-1111-1111-111111111111', '2026-12-30', 'push', 'prog', 'Bench', 2, 'reps', 8, '2026-12-30T13:00:00Z'
);

select 'watch-sync local checks passed' as result;
