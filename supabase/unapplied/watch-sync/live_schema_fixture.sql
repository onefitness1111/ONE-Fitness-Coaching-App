-- Faithful local copy of the live workout-sync schema on rivhgutksyddeckieknc.
-- Built from read-only catalog queries on 2026-12-30. No client data. No secrets.
-- Live Postgres is 17.6. This fixture is written for Postgres 16+ / 17.
--
-- Stubbed, not copied, because they are not required to exercise workout-log
-- or live-set writes:
--   client_records_copy_tips, protect_challenge_badges,
--   client_records_preserve_signatures, client_records_stamp_measurement,
--   client_records_stamp_swap, prevent_client_ai_draft_self_approve
--   dashboard_bootstrap, client_last_log_on
-- profiles and clients are reduced to the columns the copied functions and
-- foreign keys need.

do $$ begin create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
do $$ begin create role service_role nologin; exception when duplicate_object then null; end $$;

-- Production rivhgutksyddeckieknc default privileges, read-only catalog 2026-12-30.
-- New public functions and tables grant anon, authenticated, and service_role.
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;

create extension if not exists pgcrypto;
create schema if not exists auth;

create or replace function auth.jwt() returns jsonb language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim', true), ''),
    nullif(current_setting('request.jwt.claims', true), '')
  )::jsonb
$$;
create or replace function auth.role() returns text language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.role', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role')
  )::text
$$;
create or replace function auth.uid() returns uuid language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.sub', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
  )::uuid
$$;

create table public.profiles (
  id uuid primary key,
  role text not null,
  deleted_at timestamptz
);
create table public.clients (
  profile_id uuid primary key references public.profiles(id)
);
create table public.client_records (
  profile_id uuid primary key references public.clients(profile_id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  measurements_at timestamptz,
  swaps_at timestamptz,
  swap_log_id text,
  nutrition_tips text,
  workout_tips text
);
create table public.live_day_runs (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null,
  log_date date not null,
  day_id text not null,
  program_id text,
  started_by uuid,
  started_role text not null check (started_role = any (array['client','coach','owner'])),
  trainer_id uuid,
  started_at timestamptz not null default now(),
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
  constraint live_set_logs_client_id_log_date_day_id_exercise_name_set_n_key
    unique (client_id, log_date, day_id, exercise_name, set_num)
);
create index live_day_runs_open_idx on public.live_day_runs (client_id) where ended_at is null;
create unique index live_day_runs_open_uniq on public.live_day_runs (client_id, log_date, day_id) where ended_at is null;
create index live_set_logs_attempt_idx on public.live_set_logs (client_id, log_date, program_id, day_id, attempt_id);
create index live_set_logs_client_idx on public.live_set_logs (client_id, log_date);
create index live_set_logs_recent_idx on public.live_set_logs (updated_at);

alter table public.client_records enable row level security;
alter table public.live_day_runs enable row level security;
alter table public.live_set_logs enable row level security;

grant all on public.client_records, public.live_day_runs, public.live_set_logs to anon, authenticated, service_role;

create or replace function public.current_user_role() returns text
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
  select p.role from public.profiles p
  where auth.uid() is not null and p.id = auth.uid() and p.deleted_at is null;
$$;
create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
  select auth.uid() is not null and coalesce(public.current_user_role() = 'owner', false);
$$;
create or replace function public.coach_works_with_client(p_client uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select public.is_owner()
    or auth.uid() = p_client
    or (public.current_user_role() = 'coach' and exists (
      select 1 from public.clients c where c.profile_id = p_client
    ));
$$;

create policy client_records_select_self_or_staff on public.client_records
  for select using ((profile_id = (select auth.uid())) or ((select public.current_user_role()) = any (array['coach','owner'])));
create policy client_records_update_self_or_staff on public.client_records
  for update using ((profile_id = (select auth.uid())) or ((select public.current_user_role()) = any (array['coach','owner'])))
  with check ((profile_id = (select auth.uid())) or ((select public.current_user_role()) = any (array['coach','owner'])));
create policy client_records_upsert_self_or_staff on public.client_records
  for insert with check ((profile_id = (select auth.uid())) or ((select public.current_user_role()) = any (array['coach','owner'])));
create policy live_day_runs_rw on public.live_day_runs
  for all using ((client_id = (select auth.uid())) or (select public.is_owner()) or public.coach_works_with_client(client_id))
  with check ((client_id = (select auth.uid())) or (select public.is_owner()) or public.coach_works_with_client(client_id));
create policy live_set_logs_rw on public.live_set_logs
  for all using ((client_id = (select auth.uid())) or (select public.is_owner()) or public.coach_works_with_client(client_id))
  with check ((client_id = (select auth.uid())) or (select public.is_owner()) or public.coach_works_with_client(client_id));

create or replace function public.upsert_live_set(
  p_client uuid, p_date date, p_day text, p_program text, p_exercise text,
  p_set integer, p_field text, p_value numeric, p_at timestamptz
) returns void language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
  if auth.uid() is null
     or (auth.uid() is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;
  if p_field not in ('reps', 'weight') then
    raise exception 'unknown field %', p_field;
  end if;
  insert into public.live_set_logs (client_id, log_date, day_id, program_id, exercise_name, set_num)
  values (p_client, p_date, p_day, p_program, p_exercise, p_set)
  on conflict (client_id, log_date, day_id, exercise_name, set_num) do nothing;
  if p_field = 'reps' then
    update public.live_set_logs
       set reps = p_value::int, reps_at = p_at, reps_by = auth.uid(), updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and (p_program is null or program_id is null or program_id = p_program)
       and (reps_at is null or reps_at < p_at);
  else
    update public.live_set_logs
       set weight = p_value, weight_at = p_at, weight_by = auth.uid(), updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and (p_program is null or program_id is null or program_id = p_program)
       and (weight_at is null or weight_at < p_at);
  end if;
end;
$$;

create or replace function public.append_workout_log(p_client uuid, p_entry jsonb)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
  row_data jsonb;
  logs jsonb;
  entry_id text;
  i int;
  found boolean := false;
begin
  if auth.uid() is null
     or (auth.uid() is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;
  if p_entry is null or coalesce(p_entry->>'id', '') = '' then
    raise exception 'A workout needs an id.';
  end if;
  select data into row_data from public.client_records where profile_id = p_client for update;
  if row_data is null then
    insert into public.client_records (profile_id, data)
    values (p_client, jsonb_build_object('workoutLogs', jsonb_build_array(p_entry)));
    return;
  end if;
  logs := coalesce(row_data->'workoutLogs', '[]'::jsonb);
  if jsonb_typeof(logs) <> 'array' then logs := '[]'::jsonb; end if;
  entry_id := p_entry->>'id';
  for i in 0 .. jsonb_array_length(logs) - 1 loop
    if logs->i->>'id' = entry_id then
      logs := jsonb_set(logs, array[i::text], p_entry);
      found := true;
      exit;
    end if;
  end loop;
  if not found then logs := logs || jsonb_build_array(p_entry); end if;
  update public.client_records set data = jsonb_set(row_data, '{workoutLogs}', logs, true)
   where profile_id = p_client;
end;
$$;

create or replace function public.start_live_day(
  p_client uuid, p_date date, p_day text, p_program text, p_role text, p_trainer uuid
) returns uuid language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare
  existing uuid;
  new_id uuid;
  marker text;
begin
  if auth.uid() is null then raise exception 'Not allowed.'; end if;
  if p_role not in ('client', 'coach', 'owner') then raise exception 'Not allowed.'; end if;
  if auth.uid() is distinct from p_client
     and not coalesce(public.is_owner(), false)
     and not coalesce(public.coach_works_with_client(p_client), false) then
    raise exception 'Not allowed.';
  end if;
  if p_role = 'client' and auth.uid() is distinct from p_client and not coalesce(public.is_owner(), false) then
    raise exception 'Not allowed.';
  end if;
  update public.live_day_runs set ended_at = now()
   where client_id = p_client and ended_at is null
     and (day_id is distinct from p_day or log_date is distinct from p_date);
  update public.live_set_logs set ended_at = now()
   where client_id = p_client and ended_at is null
     and exercise_name in ('__day_started_coach__', '__day_started_client__')
     and (day_id is distinct from p_day or log_date is distinct from p_date);
  select id into existing from public.live_day_runs
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null
   limit 1;
  if existing is not null then
    if p_role in ('coach', 'owner') then
      update public.live_day_runs
         set started_role = p_role, trainer_id = coalesce(p_trainer, trainer_id), started_by = auth.uid()
       where id = existing;
    end if;
    return existing;
  end if;
  insert into public.live_day_runs (client_id, log_date, day_id, program_id, started_by, started_role, trainer_id)
  values (p_client, p_date, p_day, p_program, auth.uid(), p_role, p_trainer)
  returning id into new_id;
  marker := case when p_role = 'client' then '__day_started_client__' else '__day_started_coach__' end;
  insert into public.live_set_logs (client_id, log_date, day_id, program_id, exercise_name, set_num, reps, reps_at, reps_by)
  values (p_client, p_date, p_day, p_program, marker, 0, 0, now(), auth.uid())
  on conflict (client_id, log_date, day_id, exercise_name, set_num)
  do update set ended_at = null, updated_at = now(), reps_at = now(), reps_by = auth.uid();
  return new_id;
end;
$$;

create or replace function public.end_live_logs(p_client uuid, p_date date, p_day text default null)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
  if auth.uid() is null
     or (auth.uid() is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;
  if p_day is null then
    update public.live_set_logs set ended_at = now()
     where client_id = p_client and log_date = p_date and ended_at is null;
    update public.live_day_runs set ended_at = now()
     where client_id = p_client and log_date = p_date and ended_at is null;
    return;
  end if;
  update public.live_set_logs set ended_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null;
  update public.live_day_runs set ended_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null;
end;
$$;

create or replace function public.end_open_live_days(p_client uuid)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
  if auth.uid() is null
     or (auth.uid() is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;
  update public.live_day_runs set ended_at = now() where client_id = p_client and ended_at is null;
  update public.live_set_logs set ended_at = now()
   where client_id = p_client and ended_at is null
     and exercise_name in ('__day_started_coach__', '__day_started_client__');
end;
$$;

create or replace function public.close_stale_live_days(p_idle interval default '03:00:00'::interval)
returns integer language plpgsql security definer set search_path to 'public' as $$
declare closed integer;
begin
  update public.live_day_runs r set ended_at = now()
   where r.ended_at is null and r.started_at < now() - p_idle
     and not exists (
       select 1 from public.live_set_logs s
        where s.client_id = r.client_id and s.log_date = r.log_date and s.day_id = r.day_id
          and s.updated_at >= now() - p_idle
     );
  get diagnostics closed = row_count;
  update public.live_set_logs s set ended_at = now()
   where s.ended_at is null
     and s.exercise_name in ('__day_started_coach__', '__day_started_client__')
     and (
       not exists (
         select 1 from public.live_day_runs r
          where r.client_id = s.client_id and r.log_date = s.log_date and r.day_id = s.day_id and r.ended_at is null
       )
       or (
         s.updated_at < now() - p_idle
         and not exists (
           select 1 from public.live_set_logs a
            where a.client_id = s.client_id and a.log_date = s.log_date and a.day_id = s.day_id
              and a.updated_at >= now() - p_idle
              and a.exercise_name not in ('__day_started_coach__', '__day_started_client__')
         )
       )
     );
  return closed;
end;
$$;

create or replace function public.patch_client_record(p_client uuid, p_patch jsonb)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare row_data jsonb; k text;
begin
  if auth.role() is distinct from 'service_role'
     and (auth.uid() is null
          or (auth.uid() is distinct from p_client
              and coalesce(public.current_user_role(), '') not in ('coach', 'owner'))) then
    raise exception 'Not allowed.';
  end if;
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' then
    raise exception 'Nothing to save.';
  end if;
  for k in select jsonb_object_keys(p_patch) loop
    if k not in ('workoutLogs', 'savedPrograms', 'programDays') then
      raise exception 'That part of the record cannot be saved this way.';
    end if;
  end loop;
  select data into row_data from public.client_records where profile_id = p_client for update;
  if row_data is null then
    insert into public.client_records (profile_id, data) values (p_client, p_patch);
    return;
  end if;
  update public.client_records set data = coalesce(row_data, '{}'::jsonb) || p_patch where profile_id = p_client;
end;
$$;

revoke all on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) from public, anon;
grant execute on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) to authenticated, service_role;
revoke all on function public.append_workout_log(uuid, jsonb) from public, anon;
grant execute on function public.append_workout_log(uuid, jsonb) to authenticated, service_role;
revoke all on function public.start_live_day(uuid, date, text, text, text, uuid) from public, anon;
grant execute on function public.start_live_day(uuid, date, text, text, text, uuid) to authenticated, service_role;
revoke all on function public.end_live_logs(uuid, date, text) from public, anon;
grant execute on function public.end_live_logs(uuid, date, text) to authenticated, service_role;
revoke all on function public.end_open_live_days(uuid) from public, anon;
grant execute on function public.end_open_live_days(uuid) to authenticated, service_role;
revoke all on function public.close_stale_live_days(interval) from public, anon, authenticated;
grant execute on function public.close_stale_live_days(interval) to service_role;
revoke all on function public.patch_client_record(uuid, jsonb) from public, anon;
grant execute on function public.patch_client_record(uuid, jsonb) to authenticated, service_role;

-- Session tables used by watch authorization. Catalog copied from live.
create table if not exists public.bookings (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null,
  trainer_id uuid not null,
  date date not null,
  slot_min integer not null,
  session_type text not null default 'semi-private',
  cancelled_at timestamptz,
  attendance_status text,
  duration_min integer
);
alter table public.bookings enable row level security;
grant select, insert, update, delete on public.bookings to authenticated, service_role;

create table if not exists public.session_runs (
  id uuid primary key default gen_random_uuid(),
  trainer_id uuid not null,
  date date not null,
  slot_min integer not null,
  session_type text not null default 'semi-private',
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  duration_min integer not null default 60
);
alter table public.session_runs enable row level security;
grant select, insert, update on public.session_runs to authenticated, service_role;

create table if not exists public.platform_settings (
  id text primary key,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
insert into public.platform_settings(id, data)
values ('default', '{"businessTimeZone":"America/Los_Angeles"}')
on conflict (id) do update set data = excluded.data;

grant usage on schema public to anon, authenticated, service_role;
grant usage on schema auth to anon, authenticated, service_role;
