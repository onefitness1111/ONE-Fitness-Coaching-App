-- Session boundary for watch visibility. Local only.
\set ON_ERROR_STOP on

create table if not exists public.trainers (
  profile_id uuid primary key references public.profiles(id)
);
create table if not exists public.bookings (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null,
  trainer_id uuid not null,
  date date not null,
  slot_min integer not null,
  session_type text not null default 'training',
  cancelled_at timestamptz,
  attendance_status text,
  duration_min integer
);
alter table public.bookings add column if not exists attendance_status text;
create table if not exists public.session_runs (
  id uuid primary key default gen_random_uuid(),
  trainer_id uuid not null,
  date date not null,
  slot_min integer not null,
  session_type text not null default 'training',
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  duration_min integer not null default 60
);
create table if not exists public.platform_settings (
  id text primary key,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
insert into public.platform_settings(id, data)
values ('default', '{"businessTimeZone":"America/Los_Angeles"}')
on conflict (id) do update set data = excluded.data;

insert into public.profiles(id, role) values
  ('11111111-1111-1111-1111-111111111111', 'client'),
  ('33333333-3333-3333-3333-333333333333', 'coach')
on conflict do nothing;
insert into public.clients(profile_id) values ('11111111-1111-1111-1111-111111111111')
on conflict do nothing;
insert into public.trainers(profile_id) values ('33333333-3333-3333-3333-333333333333')
on conflict do nothing;

-- Client solo on iPhone + watch: client live run, no booking, stays private.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select public.start_live_day('11111111-1111-1111-1111-111111111111', current_date, 'solo-day', 'prog', 'client', null);
select public.watch_upsert_own_set(current_date, 'solo-day', 'prog', 'Bench', 1, 'reps', 8, now(), 'att-solo');
reset role;
do $$
declare visible int; legacy int; coach_sees text;
begin
  select count(*) into legacy from live_set_logs
   where exercise_name = 'Bench' and day_id = 'solo-day' and ended_at is null;
  perform set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
  set local role authenticated;
  coach_sees := public.watch_open_attempt('11111111-1111-1111-1111-111111111111', current_date, 'solo-day');
  select count(*) into visible from watch_live_sets where attempt_id = 'att-solo';
  if legacy <> 0 or coach_sees is not null or visible <> 0 then
    raise exception 'solo client watch was visible to the coach';
  end if;
end $$;

-- Booked session: booking window covers now, coach sees the set without logging.
reset role;
insert into public.bookings(client_id, trainer_id, date, slot_min, duration_min)
values (
  '11111111-1111-1111-1111-111111111111',
  '33333333-3333-3333-3333-333333333333',
  (now() at time zone 'America/Los_Angeles')::date,
  (extract(hour from now() at time zone 'America/Los_Angeles')::int * 60
    + extract(minute from now() at time zone 'America/Los_Angeles')::int),
  60
);
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select public.watch_upsert_own_set(current_date, 'booked-day', 'prog', 'Row', 1, 'reps', 10, now(), 'att-booked');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
do $$
declare seen text; reps int;
begin
  seen := public.watch_open_attempt('11111111-1111-1111-1111-111111111111', current_date, 'booked-day');
  select live_set_logs.reps into reps from live_set_logs where day_id = 'booked-day' and exercise_name = 'Row';
  if seen is distinct from 'att-booked' or reps <> 10 then
    raise exception 'booked session did not show the watch set';
  end if;
end $$;
reset role;
update public.bookings set cancelled_at = now()
 where client_id = '11111111-1111-1111-1111-111111111111'
   and slot_min <> 30 and slot_min <> 45 and cancelled_at is null;

-- Coach opens the session and sees watch sets without logging a set first.
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select public.watch_upsert_own_set(current_date, 'coach-day', 'prog', 'Curl', 1, 'weight', 30, now(), 'att-coach');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select public.start_live_day('11111111-1111-1111-1111-111111111111', current_date, 'coach-day', 'prog', 'coach', '33333333-3333-3333-3333-333333333333');
do $$
declare seen text; w numeric;
begin
  seen := public.watch_open_attempt('11111111-1111-1111-1111-111111111111', current_date, 'coach-day');
  select live_set_logs.weight into w from live_set_logs where day_id = 'coach-day' and exercise_name = 'Curl';
  if seen is distinct from 'att-coach' or w <> 30 then
    raise exception 'coach opening the session did not reveal the watch set';
  end if;
end $$;

-- Coach opens the scheduled session (session_runs) and sees the watch set
-- without logging a set and without start_live_day.
reset role;
insert into public.bookings(client_id, trainer_id, date, slot_min, duration_min)
values (
  '11111111-1111-1111-1111-111111111111',
  '33333333-3333-3333-3333-333333333333',
  (now() at time zone 'America/Los_Angeles')::date,
  30,
  60
);
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select public.watch_upsert_own_set(
  (now() at time zone 'America/Los_Angeles')::date, 'open-day', 'prog', 'Press', 1, 'reps', 6, now(), 'att-open'
);
reset role;
insert into public.session_runs(trainer_id, date, slot_min, session_type)
values (
  '33333333-3333-3333-3333-333333333333',
  (now() at time zone 'America/Los_Angeles')::date,
  30,
  'training'
);
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
do $$
declare seen text;
begin
  seen := public.watch_open_attempt(
    '11111111-1111-1111-1111-111111111111',
    (now() at time zone 'America/Los_Angeles')::date,
    'open-day'
  );
  if seen is distinct from 'att-open' then
    raise exception 'coach opening the session did not see the watch attempt';
  end if;
end $$;
reset role;
update public.session_runs set ended_at = now()
 where trainer_id = '33333333-3333-3333-3333-333333333333' and slot_min = 30 and ended_at is null;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
do $$
declare seen text;
begin
  seen := public.watch_open_attempt(
    '11111111-1111-1111-1111-111111111111',
    (now() at time zone 'America/Los_Angeles')::date,
    'open-day'
  );
  if seen is not null then
    raise exception 'ended scheduled session still exposed the watch attempt';
  end if;
end $$;

-- Ending the coach session hides the watch attempt.
select public.end_live_logs('11111111-1111-1111-1111-111111111111', current_date, 'coach-day');
do $$
declare seen text;
begin
  seen := public.watch_open_attempt('11111111-1111-1111-1111-111111111111', current_date, 'coach-day');
  if seen is not null then
    raise exception 'ended session still exposed the watch attempt';
  end if;
end $$;

-- A finished earlier session does not hide a later booking window.
reset role;
insert into public.bookings(client_id, trainer_id, date, slot_min, duration_min)
values (
  '11111111-1111-1111-1111-111111111111',
  '33333333-3333-3333-3333-333333333333',
  (now() at time zone 'America/Los_Angeles')::date,
  45,
  30
);
insert into public.session_runs(trainer_id, date, slot_min, session_type, ended_at)
values (
  '33333333-3333-3333-3333-333333333333',
  (now() at time zone 'America/Los_Angeles')::date,
  45,
  'training',
  now()
);
insert into public.bookings(client_id, trainer_id, date, slot_min, duration_min)
values (
  '11111111-1111-1111-1111-111111111111',
  '33333333-3333-3333-3333-333333333333',
  (now() at time zone 'America/Los_Angeles')::date,
  (extract(hour from now() at time zone 'America/Los_Angeles')::int * 60
    + extract(minute from now() at time zone 'America/Los_Angeles')::int),
  60
);
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select public.watch_upsert_own_set(
  (now() at time zone 'America/Los_Angeles')::date, 'later-day', 'prog', 'Fly', 1, 'reps', 12, now(), 'att-later'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
do $$
declare seen text; mirrored int;
begin
  seen := public.watch_open_attempt(
    '11111111-1111-1111-1111-111111111111',
    (now() at time zone 'America/Los_Angeles')::date,
    'later-day'
  );
  if seen is distinct from 'att-later' then
    raise exception 'later booking window stayed hidden after an earlier session ended';
  end if;
  select count(*) into mirrored from live_set_logs
   where day_id = 'later-day' and exercise_name = 'Fly' and ended_at is null;
  if mirrored <> 1 then
    raise exception 'coach could not read the mirrored watch set during the later session';
  end if;
end $$;

-- Ending the covering session hides the mirrored legacy row from the coach.
reset role;
update public.bookings set cancelled_at = now()
 where client_id = '11111111-1111-1111-1111-111111111111'
   and cancelled_at is null;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
do $$
declare mirrored int;
begin
  select count(*) into mirrored from live_set_logs
   where day_id = 'later-day' and exercise_name = 'Fly' and ended_at is null;
  if mirrored <> 0 then
    raise exception 'ended session still showed the mirrored watch set';
  end if;
end $$;

select 'session boundary checks passed' as result;
