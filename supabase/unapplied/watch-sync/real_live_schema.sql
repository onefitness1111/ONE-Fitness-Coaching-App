-- real_live_schema_v4.sql
-- Live-derived schema fixture built from READ-ONLY catalog queries on live Supabase
-- rivhgutksyddeckieknc (PostgreSQL 17.6). Schema only: no client data, no secrets.
--
-- INCLUDED (authorization & write-affecting objects for Watch live viewing):
--   Tables: profiles (with auth.users FK), trainers, clients, coach_permissions, client_records,
--           bookings, session_runs, live_day_runs, live_set_logs, live_log_notes, platform_settings
--   Policies: all 31 live RLS policies on these 11 tables
--   Triggers: all 6 client_records triggers, profiles trg_prevent_role_escalation,
--             bookings trg_bookings_set_updated_at + block_client_past_day_change + reject_coach_late_cancel_window
--   Functions: all live RPCs/helpers touching live_day_runs, live_set_logs, client_records, session_runs,
--              bookings auth (current_user_role, is_owner, is_coach, is_staff, has_coach_permission,
--              coach_works_with_client, session_fee_today, session_fee_starts_at, admin_delete_auth_user,
--              upsert_live_set, append_workout_log, patch_client_record, start_live_day, end_live_logs,
--              end_open_live_days, close_stale_live_days, close_recent_expired_session_runs)
--   Default privileges & supabase_realtime publication matching live.
--
-- INTENTIONALLY OMITTED (documented in DESIGN.md Section 2):
--   - Non-auth columns on profiles/clients/trainers (PII/billing/marketing columns not used by Watch auth)
--   - booking_balance_allowed(uuid, text) stubbed to return TRUE (models a client in good standing,
--     the worst-case security baseline, without pulling in billing ledger tables)
--   - Billing, fee, waiver, single-session credit, waitlist, SMS, and activity-log triggers on
--     bookings/clients/profiles/trainers/platform_settings (depend on ~85 unrelated tables)
--   - Unrelated SECURITY DEFINER functions (billing, Stripe, badges, chat, waivers, intake, etc.)
--   - Public views: live has 0 views in schema public.

-- Production default privileges grant EXECUTE on new public functions and ALL on new public tables
-- to anon, authenticated, and service_role. Any migration must explicitly REVOKE unwanted grants.
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;

do $$ begin create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
do $$ begin create role service_role nologin; exception when duplicate_object then null; end $$;

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create schema if not exists auth;

-- Minimal auth.users table for profiles FK parity
create table if not exists auth.users (id uuid primary key);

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

grant usage on schema public, auth, extensions to anon, authenticated, service_role;

-- =============================================================================
-- TABLES
-- =============================================================================
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role = any (array['owner'::text, 'coach'::text, 'client'::text])),
  email text,
  calendar_token text,
  deleted_at timestamptz
);
create table public.trainers (
  profile_id uuid primary key references public.profiles(id) on delete cascade
);
create table public.clients (
  profile_id uuid primary key references public.profiles(id) on delete cascade,
  primary_trainer_id uuid references public.trainers(profile_id) on delete set null,
  referred_by_trainer_id uuid references public.trainers(profile_id),
  booking_location text check (booking_location is null or (char_length(booking_location) >= 1 and char_length(booking_location) <= 120))
);
create table public.coach_permissions (
  profile_id uuid primary key references public.profiles(id) on delete cascade,
  billing_access boolean not null default false,
  charge_fees boolean not null default false,
  edit_plans boolean not null default false,
  send_texts boolean not null default false,
  manage_other_schedules boolean not null default false,
  see_own_revenue boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by uuid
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
  started_role text not null check (started_role = any (array['client'::text, 'coach'::text, 'owner'::text])),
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
create table public.live_log_notes (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null,
  log_date date not null,
  day_id text not null,
  exercise_name text not null,
  author_id uuid not null,
  author_role text,
  author_name text,
  body text not null,
  created_at timestamptz not null default now()
);
create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.profiles(id) on delete cascade,
  trainer_id uuid not null references public.trainers(profile_id) on delete cascade,
  date date not null,
  slot_min integer not null,
  session_type text not null,
  discipline text,
  location jsonb,
  attendance_status text,
  attendance_marked_at timestamptz,
  is_physical_assessment boolean not null default false,
  is_staff boolean not null default false,
  created_at timestamptz not null default now(),
  recurring_series_id uuid,
  recurring_weeks integer,
  recurring_active boolean not null default true,
  overridden_by text,
  overridden_at timestamptz,
  override_reason text check (override_reason = any (array['capacity'::text, 'conflict'::text])),
  cancelled_at timestamptz,
  cancelled_by uuid references public.profiles(id),
  cancellation_scope text check (cancellation_scope = any (array['instance'::text, 'series'::text])),
  plan_id text,
  duration_min integer,
  client_started_at timestamptz,
  confirmation_emailed_at timestamptz,
  updated_at timestamptz not null default now(),
  counts_toward_pay boolean not null default true,
  cancel_reason text
);
create table public.session_runs (
  id uuid primary key default gen_random_uuid(),
  trainer_id uuid not null references public.profiles(id) on delete cascade,
  date date not null,
  slot_min integer not null,
  session_type text not null,
  location text,
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  created_at timestamptz not null default now(),
  duration_min integer not null default 60
);
create table public.platform_settings (
  id text primary key default 'global'::text,
  location_id uuid,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id)
);

-- =============================================================================
-- INDEXES (exact from live pg_indexes)
-- =============================================================================
CREATE INDEX bookings_cancelled_at_idx ON public.bookings USING btree (cancelled_at) WHERE (cancelled_at IS NOT NULL);
CREATE INDEX bookings_cancelled_by_idx ON public.bookings USING btree (cancelled_by);
CREATE INDEX bookings_client_date_idx ON public.bookings USING btree (client_id, date);
CREATE INDEX bookings_client_idx ON public.bookings USING btree (client_id);
CREATE INDEX bookings_date_idx ON public.bookings USING btree (date);
CREATE INDEX bookings_recurring_series_idx ON public.bookings USING btree (recurring_series_id);
CREATE INDEX bookings_trainer_date_idx ON public.bookings USING btree (trainer_id, date);
CREATE INDEX clients_primary_trainer_id_idx ON public.clients USING btree (primary_trainer_id);
CREATE INDEX clients_referred_by_trainer_id_idx ON public.clients USING btree (referred_by_trainer_id);
CREATE INDEX live_day_runs_open_idx ON public.live_day_runs USING btree (client_id) WHERE (ended_at IS NULL);
CREATE UNIQUE INDEX live_day_runs_open_uniq ON public.live_day_runs USING btree (client_id, log_date, day_id) WHERE (ended_at IS NULL);
CREATE INDEX live_set_logs_attempt_idx ON public.live_set_logs USING btree (client_id, log_date, program_id, day_id, attempt_id);
CREATE INDEX live_set_logs_client_idx ON public.live_set_logs USING btree (client_id, log_date);
CREATE INDEX live_set_logs_recent_idx ON public.live_set_logs USING btree (updated_at);
CREATE INDEX platform_settings_updated_by_idx ON public.platform_settings USING btree (updated_by);
CREATE UNIQUE INDEX profiles_calendar_token_key ON public.profiles USING btree (calendar_token) WHERE (calendar_token IS NOT NULL);
CREATE UNIQUE INDEX profiles_unique_email ON public.profiles USING btree (lower(btrim(email))) WHERE ((COALESCE(btrim(email), ''::text) <> ''::text) AND (deleted_at IS NULL));
CREATE INDEX session_runs_live_idx ON public.session_runs USING btree (date, slot_min) WHERE (ended_at IS NULL);
CREATE UNIQUE INDEX session_runs_live_uniq ON public.session_runs USING btree (trainer_id, date, slot_min) WHERE (ended_at IS NULL);

-- =============================================================================
-- RLS ENABLED + EXACT TABLE GRANTS
-- =============================================================================
alter table public.profiles enable row level security;
alter table public.trainers enable row level security;
alter table public.clients enable row level security;
alter table public.coach_permissions enable row level security;
alter table public.client_records enable row level security;
alter table public.live_day_runs enable row level security;
alter table public.live_set_logs enable row level security;
alter table public.live_log_notes enable row level security;
alter table public.bookings enable row level security;
alter table public.session_runs enable row level security;
alter table public.platform_settings enable row level security;
-- Exact live grants: ALL on core tables to anon, authenticated, service_role
grant all on public.bookings, public.client_records, public.live_day_runs, public.live_set_logs, public.live_log_notes, public.platform_settings, public.session_runs to anon, authenticated, service_role;
grant all on public.coach_permissions to authenticated, service_role;
grant select, insert, update, delete on public.profiles, public.clients, public.trainers to anon, authenticated, service_role;

-- =============================================================================
-- FUNCTIONS (exact from live pg_proc)
-- =============================================================================
create or replace function public.booking_balance_allowed(p_client uuid, p_target text default 'booking'::text)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select true;
$function$;

CREATE OR REPLACE FUNCTION public.current_user_role()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select p.role
  from public.profiles p
  where auth.uid() is not null
    and p.id = auth.uid()
    and p.deleted_at is null;
$function$
;

CREATE OR REPLACE FUNCTION public.is_owner()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select auth.uid() is not null
     and coalesce(public.current_user_role() = 'owner', false);
$function$
;

CREATE OR REPLACE FUNCTION public.is_coach()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select auth.uid() is not null
     and coalesce(public.current_user_role() = 'coach', false);
$function$
;

CREATE OR REPLACE FUNCTION public.is_staff()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select auth.uid() is not null
     and coalesce(public.current_user_role() in ('coach', 'owner'), false);
$function$
;

CREATE OR REPLACE FUNCTION public.has_coach_permission(p_uid uuid, p_perm text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_role text;
  v_value boolean;
begin
  if p_uid is null or p_perm is null then
    return false;
  end if;
  if p_perm not in ('billing_access', 'charge_fees', 'edit_plans', 'send_texts', 'manage_other_schedules', 'see_own_revenue') then
    return false;
  end if;
  if auth.role() is distinct from 'service_role'
     and p_uid is distinct from auth.uid()
     and public.current_user_role() is distinct from 'owner' then
    return false;
  end if;

  select p.role into v_role from public.profiles p where p.id = p_uid and p.deleted_at is null;
  if v_role = 'owner' then
    return true;
  end if;
  if v_role is distinct from 'coach' then
    return false;
  end if;

  select (to_jsonb(cp) ->> p_perm)::boolean into v_value
  from public.coach_permissions cp
  where cp.profile_id = p_uid;
  return coalesce(v_value, false);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.coach_works_with_client(p_client uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select
    public.is_owner()
    or auth.uid() = p_client
    or (
      public.current_user_role() = 'coach'
      and exists (
        select 1 from public.clients c
        where c.profile_id = p_client
      )
    );
$function$
;

CREATE OR REPLACE FUNCTION public.client_records_copy_tips()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
declare
  v_workout text;
begin
  new.nutrition_tips := null;
  new.workout_tips := null;
  if new.data is null then
    return new;
  end if;

  if jsonb_typeof(new.data->'nutrition') = 'object' then
    new.nutrition_tips := nullif(btrim(new.data->'nutrition'->>'tips'), '');
  end if;

  v_workout := null;
  if jsonb_typeof(new.data->'savedPrograms') = 'array' then
    select nullif(btrim(elem->>'tips'), '')
      into v_workout
      from jsonb_array_elements(new.data->'savedPrograms') with ordinality as t(elem, ord)
     where coalesce(elem->>'status', '') = 'active'
       and coalesce(elem->>'type', 'workout') is distinct from 'nutrition'
     order by ord
     limit 1;
  end if;
  new.workout_tips := v_workout;
  return new;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.protect_challenge_badges()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.role() = 'service_role' or public.current_user_role() in ('coach', 'owner') then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.data = coalesce(new.data, '{}'::jsonb) - 'challengeBadges';
    return new;
  end if;
  new.data = jsonb_set(
    coalesce(new.data, '{}'::jsonb),
    '{challengeBadges}',
    coalesce(old.data->'challengeBadges', '[]'::jsonb),
    true
  );
  return new;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.client_records_preserve_signatures()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if coalesce(auth.role(), '') in ('authenticated', 'anon') then
    if tg_op = 'UPDATE' and old.data ? 'signatures' then
      new.data := jsonb_set(
        coalesce(new.data, '{}'::jsonb),
        '{signatures}',
        old.data->'signatures',
        true
      );
    else
      new.data := coalesce(new.data, '{}'::jsonb) - 'signatures';
    end if;
  end if;
  return new;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.client_records_stamp_measurement()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
declare
  before_n int := 0;
  after_n  int := 0;
begin
  if jsonb_typeof(new.data -> 'measurements') = 'array' then
    after_n := jsonb_array_length(new.data -> 'measurements');
  end if;
  if tg_op = 'UPDATE' and jsonb_typeof(old.data -> 'measurements') = 'array' then
    before_n := jsonb_array_length(old.data -> 'measurements');
  end if;
  if after_n > before_n then
    new.measurements_at := now();
  elsif tg_op = 'UPDATE' then
    new.measurements_at := old.measurements_at;
  else
    new.measurements_at := null;
  end if;
  return new;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.client_records_stamp_swap()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
declare
  new_logs jsonb := '[]'::jsonb;
  old_logs jsonb := '[]'::jsonb;
  e jsonb;
  prev jsonb;
begin
  if tg_op = 'UPDATE' then
    new.swaps_at := old.swaps_at;
    new.swap_log_id := old.swap_log_id;
    if (new.data -> 'workoutLogs') is not distinct from (old.data -> 'workoutLogs') then
      return new;
    end if;
    if jsonb_typeof(old.data -> 'workoutLogs') = 'array' then
      old_logs := old.data -> 'workoutLogs';
    end if;
  else
    new.swaps_at := null;
    new.swap_log_id := null;
  end if;
  if jsonb_typeof(new.data -> 'workoutLogs') = 'array' then
    new_logs := new.data -> 'workoutLogs';
  end if;

  for e in select value from jsonb_array_elements(new_logs) loop
    if jsonb_typeof(e -> 'swaps') = 'array' and jsonb_array_length(e -> 'swaps') > 0 then
      prev := null;
      select value into prev from jsonb_array_elements(old_logs)
       where value ->> 'id' = e ->> 'id' limit 1;
      if prev is null or (prev -> 'swaps') is distinct from (e -> 'swaps') then
        new.swaps_at := now();
        new.swap_log_id := e ->> 'id';
      end if;
    end if;
  end loop;
  return new;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.prevent_client_ai_draft_self_approve()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

declare

  old_programs jsonb;

  rebuilt jsonb;

  entry jsonb;

  prior jsonb;

begin

  if auth.role() = 'service_role' or public.current_user_role() in ('coach', 'owner') then

    return new;

  end if;



  old_programs := coalesce(old.data->'savedPrograms', '[]'::jsonb);

  rebuilt := '[]'::jsonb;

  for entry in select * from jsonb_array_elements(coalesce(new.data->'savedPrograms', '[]'::jsonb))

  loop

    select value into prior from jsonb_array_elements(old_programs) value

      where value->>'id' = entry->>'id' limit 1;



    if prior is not null

       and prior->>'source' = 'ai'

       and prior->>'status' = 'draft'

       and entry->>'status' is distinct from 'draft'

    then

      entry := jsonb_set(entry, '{status}', '"draft"');

    end if;



    rebuilt := rebuilt || jsonb_build_array(entry);

  end loop;

  new.data := jsonb_set(new.data, '{savedPrograms}', rebuilt);



  old_programs := coalesce(old.data->'savedNutritionPrograms', '[]'::jsonb);

  rebuilt := '[]'::jsonb;

  for entry in select * from jsonb_array_elements(coalesce(new.data->'savedNutritionPrograms', '[]'::jsonb))

  loop

    select value into prior from jsonb_array_elements(old_programs) value

      where value->>'id' = entry->>'id' limit 1;



    if prior is not null

       and prior->>'source' = 'ai'

       and prior->>'status' = 'draft'

       and entry->>'status' is distinct from 'draft'

    then

      entry := jsonb_set(entry, '{status}', '"draft"');

    end if;



    rebuilt := rebuilt || jsonb_build_array(entry);

  end loop;

  new.data := jsonb_set(new.data, '{savedNutritionPrograms}', rebuilt);



  return new;

end;

$function$
;

CREATE OR REPLACE FUNCTION public.bookings_set_updated_at()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  new.updated_at := now();
  return new;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.upsert_live_set(p_client uuid, p_date date, p_day text, p_program text, p_exercise text, p_set integer, p_field text, p_value numeric, p_at timestamp with time zone)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if auth.uid() is null
     or (
       auth.uid() is distinct from p_client
       and not coalesce(public.is_owner(), false)
       and not coalesce(public.coach_works_with_client(p_client), false)
     ) then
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
$function$
;

CREATE OR REPLACE FUNCTION public.append_workout_log(p_client uuid, p_entry jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  row_data jsonb;
  logs jsonb;
  entry_id text;
  i int;
  found boolean := false;
begin
  if auth.uid() is null
     or (
       auth.uid() is distinct from p_client
       and not coalesce(public.is_owner(), false)
       and not coalesce(public.coach_works_with_client(p_client), false)
     ) then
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
  if jsonb_typeof(logs) <> 'array' then
    logs := '[]'::jsonb;
  end if;
  entry_id := p_entry->>'id';
  for i in 0 .. jsonb_array_length(logs) - 1 loop
    if logs->i->>'id' = entry_id then
      logs := jsonb_set(logs, array[i::text], p_entry);
      found := true;
      exit;
    end if;
  end loop;
  if not found then
    logs := logs || jsonb_build_array(p_entry);
  end if;
  update public.client_records
     set data = jsonb_set(row_data, '{workoutLogs}', logs, true)
   where profile_id = p_client;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.patch_client_record(p_client uuid, p_patch jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  row_data jsonb;
  k text;
begin
  if auth.role() is distinct from 'service_role'
     and (
       auth.uid() is null
       or (
         auth.uid() is distinct from p_client
         and coalesce(public.current_user_role(), '') not in ('coach', 'owner')
       )
     ) then
    raise exception 'Not allowed.';
  end if;
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' then
    raise exception 'Nothing to save.';
  end if;
  p_patch := p_patch - 'signatures';
  if p_patch = '{}'::jsonb then
    return;
  end if;
  if p_patch ? 'foodLog'
     and auth.role() is distinct from 'service_role'
     and auth.uid() is distinct from p_client
     and coalesce(public.current_user_role(), '') is distinct from 'owner' then
    raise exception 'Only the client can update their food log.';
  end if;
  if p_patch ? 'nutritionDisplay'
     and jsonb_typeof(p_patch->'nutritionDisplay') is distinct from 'object' then
    raise exception 'Nothing to save.';
  end if;
  if p_patch ? 'healthDisplay'
     and jsonb_typeof(p_patch->'healthDisplay') is distinct from 'object' then
    raise exception 'Nothing to save.';
  end if;
  for k in select jsonb_object_keys(p_patch) loop
    if k not in (
      'nutrition', 'myMeals', 'savedNutritionPrograms',
      'measurements', 'trainerNotes', 'photos', 'intake',
      'foodLog', 'progressGoal', 'nutritionDisplay', 'healthDisplay',
      'habitSettings', 'habitLogs', 'comms', 'savedPrograms', 'programDays',
      'workoutLogs', 'challengeProgress', 'challengeBadges', 'programRefresh',
      'workoutCompleteSeen', 'reviewPromptConsidered', 'tourSeen'
    ) then
      raise exception 'That part of the record cannot be saved this way.';
    end if;
  end loop;

  select data into row_data
    from public.client_records
   where profile_id = p_client
   for update;
  if row_data is null then
    insert into public.client_records (profile_id, data) values (p_client, p_patch);
    return;
  end if;
  update public.client_records
     set data = coalesce(row_data, '{}'::jsonb) || p_patch
   where profile_id = p_client;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.start_live_day(p_client uuid, p_date date, p_day text, p_program text, p_role text, p_trainer uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  existing uuid;
  new_id uuid;
  marker text;
begin
  if auth.uid() is null then
    raise exception 'Not allowed.';
  end if;
  if p_role not in ('client', 'coach', 'owner') then
    raise exception 'Not allowed.';
  end if;
  if auth.uid() is distinct from p_client
     and not coalesce(public.is_owner(), false)
     and not coalesce(public.coach_works_with_client(p_client), false) then
    raise exception 'Not allowed.';
  end if;
  if p_role = 'client' and auth.uid() is distinct from p_client and not coalesce(public.is_owner(), false) then
    raise exception 'Not allowed.';
  end if;

  update public.live_day_runs
     set ended_at = now()
   where client_id = p_client
     and ended_at is null
     and (day_id is distinct from p_day or log_date is distinct from p_date);

  update public.live_set_logs
     set ended_at = now()
   where client_id = p_client
     and ended_at is null
     and exercise_name in ('__day_started_coach__', '__day_started_client__')
     and (day_id is distinct from p_day or log_date is distinct from p_date);

  select id into existing
  from public.live_day_runs
  where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null
  limit 1;
  if existing is not null then
    if p_role in ('coach', 'owner') then
      update public.live_day_runs
         set started_role = p_role,
             trainer_id = coalesce(p_trainer, trainer_id),
             started_by = auth.uid()
       where id = existing;
    end if;
    return existing;
  end if;

  insert into public.live_day_runs (
    client_id, log_date, day_id, program_id, started_by, started_role, trainer_id
  ) values (
    p_client, p_date, p_day, p_program, auth.uid(), p_role, p_trainer
  ) returning id into new_id;

  marker := case when p_role = 'client' then '__day_started_client__' else '__day_started_coach__' end;
  insert into public.live_set_logs (
    client_id, log_date, day_id, program_id, exercise_name, set_num, reps, reps_at, reps_by
  ) values (
    p_client, p_date, p_day, p_program, marker, 0, 0, now(), auth.uid()
  )
  on conflict (client_id, log_date, day_id, exercise_name, set_num)
  do update set ended_at = null, updated_at = now(), reps_at = now(), reps_by = auth.uid();

  return new_id;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.end_live_logs(p_client uuid, p_date date, p_day text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if auth.uid() is null
     or (
       auth.uid() is distinct from p_client
       and not coalesce(public.is_owner(), false)
       and not coalesce(public.coach_works_with_client(p_client), false)
     ) then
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
$function$
;

CREATE OR REPLACE FUNCTION public.end_open_live_days(p_client uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if auth.uid() is null
     or (
       auth.uid() is distinct from p_client
       and not coalesce(public.is_owner(), false)
       and not coalesce(public.coach_works_with_client(p_client), false)
     ) then
    raise exception 'Not allowed.';
  end if;
  update public.live_day_runs
     set ended_at = now()
   where client_id = p_client
     and ended_at is null;
  update public.live_set_logs
     set ended_at = now()
   where client_id = p_client
     and ended_at is null
     and exercise_name in ('__day_started_coach__', '__day_started_client__');
end;
$function$
;

CREATE OR REPLACE FUNCTION public.close_stale_live_days(p_idle interval DEFAULT '03:00:00'::interval)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  closed integer;
begin
  update public.live_day_runs r
     set ended_at = now()
   where r.ended_at is null
     and r.started_at < now() - p_idle
     and not exists (
       select 1
       from public.live_set_logs s
       where s.client_id = r.client_id
         and s.log_date = r.log_date
         and s.day_id = r.day_id
         and s.updated_at >= now() - p_idle
     );
  get diagnostics closed = row_count;

  -- Close leftover start markers for runs that are already ended, and
  -- start markers idle for p_idle with no recent set activity. Only the
  -- two marker names; real set rows are not updated.
  update public.live_set_logs s
     set ended_at = now()
   where s.ended_at is null
     and s.exercise_name in ('__day_started_coach__', '__day_started_client__')
     and (
       not exists (
         select 1
         from public.live_day_runs r
         where r.client_id = s.client_id
           and r.log_date = s.log_date
           and r.day_id = s.day_id
           and r.ended_at is null
       )
       or (
         s.updated_at < now() - p_idle
         and not exists (
           select 1
           from public.live_set_logs a
           where a.client_id = s.client_id
             and a.log_date = s.log_date
             and a.day_id = s.day_id
             and a.updated_at >= now() - p_idle
             and a.exercise_name not in ('__day_started_coach__', '__day_started_client__')
         )
       )
     );

  return closed;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.close_recent_expired_session_runs()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  n integer;
begin
  if auth.uid() is null
     or coalesce(public.current_user_role(), '') not in ('coach', 'owner', 'client') then
    return 0;
  end if;
  update public.session_runs
     set ended_at = started_at + make_interval(mins => duration_min)
   where ended_at is null
     and started_at + make_interval(mins => duration_min) <= now()
     and started_at + make_interval(mins => duration_min) > now() - interval '36 hours'
     and (
       trainer_id = auth.uid()
       or coalesce(public.is_owner(), false)
       or exists (
         select 1 from public.bookings b
         where b.trainer_id = session_runs.trainer_id
           and b.date = session_runs.date
           and b.slot_min = session_runs.slot_min
           and b.client_id = auth.uid()
           and b.cancelled_at is null
       )
     );
  get diagnostics n = row_count;
  return n;
end;
$function$
;

-- =============================================================================
-- TRIGGERS (exact from live pg_trigger on client_records and bookings)
-- =============================================================================
CREATE TRIGGER trg_bookings_set_updated_at BEFORE UPDATE ON public.bookings FOR EACH ROW EXECUTE FUNCTION bookings_set_updated_at();
CREATE TRIGGER client_records_copy_tips BEFORE INSERT OR UPDATE OF data ON public.client_records FOR EACH ROW EXECUTE FUNCTION client_records_copy_tips();
CREATE TRIGGER protect_challenge_badges BEFORE INSERT OR UPDATE ON public.client_records FOR EACH ROW EXECUTE FUNCTION protect_challenge_badges();
CREATE TRIGGER trg_client_records_preserve_signatures BEFORE INSERT OR UPDATE ON public.client_records FOR EACH ROW EXECUTE FUNCTION client_records_preserve_signatures();
CREATE TRIGGER trg_client_records_stamp_measurement BEFORE INSERT OR UPDATE ON public.client_records FOR EACH ROW EXECUTE FUNCTION client_records_stamp_measurement();
CREATE TRIGGER trg_client_records_stamp_swap BEFORE INSERT OR UPDATE ON public.client_records FOR EACH ROW EXECUTE FUNCTION client_records_stamp_swap();
CREATE TRIGGER trg_prevent_client_ai_draft_self_approve BEFORE UPDATE ON public.client_records FOR EACH ROW EXECUTE FUNCTION prevent_client_ai_draft_self_approve();


-- Live timezone & auth/write guard functions added for schema fidelity (Fix 1)
CREATE OR REPLACE FUNCTION public.session_fee_today()
 RETURNS date
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select (now() at time zone 'America/Los_Angeles')::date;
$function$;

CREATE OR REPLACE FUNCTION public.session_fee_starts_at(p_date date, p_slot_min integer)
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select (p_date::timestamp + make_interval(mins => coalesce(p_slot_min, 0))) at time zone 'America/Los_Angeles';
$function$;

CREATE OR REPLACE FUNCTION public.prevent_role_escalation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.role is distinct from old.role
     and public.current_user_role() is distinct from 'owner'
     and coalesce(current_setting('app.coach_code_grant', true), '') is distinct from 'on'
  then
    new.role := old.role;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.block_client_past_day_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  today date := public.session_fee_today();
begin
  if auth.uid() is null or auth.role() = 'service_role' then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if public.current_user_role() in ('owner', 'coach') then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if tg_op in ('UPDATE', 'DELETE') then
    if old.date < today then
      raise exception using message = 'Only a coach or the owner can change a session from an earlier day.', hint = 'past-day-locked';
    end if;
    if old.attendance_status in ('late-cancel', 'early-cancel', 'no-show') then
      raise exception using message = 'Your coach already marked this session. Message ONE Fitness to change it.', hint = 'attendance-locked';
    end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  if new.date < today then
    raise exception using message = 'Only a coach or the owner can change a session from an earlier day.', hint = 'past-day-locked';
  end if;
  if (tg_op = 'INSERT' and new.attendance_status is not null and new.attendance_status <> 'checked-in')
     or (tg_op = 'UPDATE' and new.attendance_status is distinct from old.attendance_status
         and (new.attendance_status is distinct from 'checked-in' or old.attendance_status is not null)) then
    raise exception using message = 'Only a coach or the owner can mark attendance.', hint = 'attendance-locked';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.reject_coach_late_cancel_window()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  role text;
  starts timestamptz;
  old_starts timestamptz;
  close_hours integer := 4;
  sched jsonb;
  raw text;
  after_start_message constant text := 'Only Check-in and No Show are available after the session starts. Ask the owner.';
begin
  if auth.role() = 'service_role' or auth.uid() is null then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  role := public.current_user_role();
  if role is distinct from 'coach' then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if tg_op = 'DELETE' then
    if old.date is null then return old; end if;
    starts := public.session_fee_starts_at(old.date, old.slot_min);
    if now() >= starts then
      raise exception using message = after_start_message, hint = 'coach-after-start-locked';
    end if;
    return old;
  end if;
  if new.date is null then return new; end if;
  select data -> 'scheduling' into sched from public.platform_settings where id = 'global';
  if sched is not null and sched ? 'noShowCancelHours' then
    raw := sched ->> 'noShowCancelHours';
    if raw ~ '^[0-9]+$' then close_hours := raw::integer; end if;
  end if;
  starts := public.session_fee_starts_at(new.date, new.slot_min);
  if tg_op = 'UPDATE' and old.date is not null then
    old_starts := public.session_fee_starts_at(old.date, old.slot_min);
    if now() >= old_starts then
      if new.attendance_status is distinct from old.attendance_status
         and coalesce(new.attendance_status, '') not in ('checked-in', 'attended', 'no-show') then
        raise exception using message = after_start_message, hint = 'coach-after-start-locked';
      end if;
      if new.date is distinct from old.date or new.slot_min is distinct from old.slot_min
         or (new.cancelled_at is not null and old.cancelled_at is null) then
        raise exception using message = after_start_message, hint = 'coach-after-start-locked';
      end if;
    end if;
  end if;
  if tg_op = 'INSERT' and now() >= starts then
    raise exception using message = after_start_message, hint = 'coach-after-start-locked';
  end if;
  if new.attendance_status = 'late-cancel'
     and (tg_op = 'INSERT' or old.attendance_status is distinct from 'late-cancel')
     and now() < starts and now() >= starts - make_interval(hours => close_hours) then
    raise exception using message = 'Late Cancel isn''t available within ' || close_hours::text || ' hours of the session. Ask the owner.', hint = 'coach-late-cancel-locked';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_delete_auth_user(p_user uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
begin
  if p_user is null then raise exception 'A user id is required.'; end if;
  if exists (select 1 from public.profiles where id = p_user and role = 'owner') then
    raise exception 'The owner account cannot be deleted.';
  end if;
  delete from auth.users where id = p_user;
end;
$function$;

CREATE TRIGGER trg_prevent_role_escalation BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.prevent_role_escalation();
CREATE TRIGGER block_client_past_day_change BEFORE INSERT OR UPDATE OR DELETE ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.block_client_past_day_change();
CREATE TRIGGER reject_coach_late_cancel_window BEFORE INSERT OR UPDATE OR DELETE ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.reject_coach_late_cancel_window();

revoke all on function public.admin_delete_auth_user(uuid) from public, anon, authenticated;
grant execute on function public.admin_delete_auth_user(uuid) to service_role;

-- =============================================================================
-- RLS POLICIES (exact from live pg_policies — includes bookings, session_runs, platform_settings)
-- =============================================================================
create policy "bookings_block_negative_balance" on public.bookings as restrictive for insert to authenticated
  with check (booking_balance_allowed(client_id, 'booking'::text));
create policy "bookings_delete_involved_or_staff" on public.bookings for delete to public
  using (((client_id = ( SELECT auth.uid() AS uid)) OR (trainer_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = 'owner'::text)));
create policy "bookings_insert_self_or_staff" on public.bookings for insert to authenticated
  with check (((client_id = ( SELECT auth.uid() AS uid)) OR (trainer_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = 'owner'::text) OR ((( SELECT current_user_role() AS current_user_role) = 'coach'::text) AND has_coach_permission(( SELECT auth.uid() AS uid), 'manage_other_schedules'::text))));
create policy "bookings_select_authenticated" on public.bookings for select to public
  using ((( SELECT auth.role() AS role) = 'authenticated'::text));
create policy "bookings_update_involved_or_staff" on public.bookings for update to public
  using (((client_id = ( SELECT auth.uid() AS uid)) OR (trainer_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = 'owner'::text)))
  with check (((client_id = ( SELECT auth.uid() AS uid)) OR (trainer_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = 'owner'::text)));
create policy "client_records_select_self_or_staff" on public.client_records for select to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = ANY (ARRAY['coach'::text, 'owner'::text]))));
create policy "client_records_update_self_or_staff" on public.client_records for update to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = ANY (ARRAY['coach'::text, 'owner'::text]))))
  with check (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = ANY (ARRAY['coach'::text, 'owner'::text]))));
create policy "client_records_upsert_self_or_staff" on public.client_records for insert to public
  with check (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = ANY (ARRAY['coach'::text, 'owner'::text]))));
create policy "clients_delete_owner_only" on public.clients for delete to public
  using ((current_user_role() = 'owner'::text));
create policy "clients_insert_self_or_staff" on public.clients for insert to public
  with check (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = ANY (ARRAY['coach'::text, 'owner'::text]))));
create policy "clients_select_self_or_staff" on public.clients for select to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = ANY (ARRAY['coach'::text, 'owner'::text]))));
create policy "clients_update_self_or_staff" on public.clients for update to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = ANY (ARRAY['coach'::text, 'owner'::text]))))
  with check (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = ANY (ARRAY['coach'::text, 'owner'::text]))));
create policy "live_day_runs_rw" on public.live_day_runs for all to public
  using (((client_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_owner() AS is_owner) OR coach_works_with_client(client_id)))
  with check (((client_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_owner() AS is_owner) OR coach_works_with_client(client_id)));
create policy "live_set_logs_rw" on public.live_set_logs for all to public
  using (((client_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_owner() AS is_owner) OR coach_works_with_client(client_id)))
  with check (((client_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_owner() AS is_owner) OR coach_works_with_client(client_id)));
create policy "platform_settings_insert_owner_only" on public.platform_settings for insert to public
  with check ((current_user_role() = 'owner'::text));
create policy "platform_settings_select_authenticated" on public.platform_settings for select to public
  using ((( SELECT auth.role() AS role) = 'authenticated'::text));
create policy "platform_settings_update_owner_only" on public.platform_settings for update to public
  using ((current_user_role() = 'owner'::text))
  with check ((current_user_role() = 'owner'::text));
create policy "profiles_select_authenticated" on public.profiles for select to public
  using ((( SELECT auth.role() AS role) = 'authenticated'::text));
create policy "profiles_update_self_or_owner" on public.profiles for update to public
  using (((id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = 'owner'::text)))
  with check (((id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = 'owner'::text)));
create policy "session_runs_insert" on public.session_runs for insert to public
  with check (((trainer_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_owner() AS is_owner)));
create policy "session_runs_select" on public.session_runs for select to public
  using (((trainer_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_owner() AS is_owner) OR (EXISTS ( SELECT 1
   FROM bookings b
  WHERE ((b.client_id = ( SELECT auth.uid() AS uid)) AND (b.date = session_runs.date) AND (b.slot_min = session_runs.slot_min) AND (b.trainer_id = session_runs.trainer_id) AND (b.cancelled_at IS NULL))))));
create policy "session_runs_update" on public.session_runs for update to public
  using (((trainer_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_owner() AS is_owner)))
  with check (((trainer_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_owner() AS is_owner)));
create policy "coach_permissions_delete_owner" on public.coach_permissions for delete to authenticated
  using (( SELECT is_owner() AS is_owner));
create policy "coach_permissions_insert_owner" on public.coach_permissions for insert to authenticated
  with check (( SELECT is_owner() AS is_owner));
create policy "coach_permissions_select" on public.coach_permissions for select to authenticated
  using ((( SELECT is_owner() AS is_owner) OR (profile_id = ( SELECT auth.uid() AS uid))));
create policy "coach_permissions_update_owner" on public.coach_permissions for update to authenticated
  using (( SELECT is_owner() AS is_owner))
  with check (( SELECT is_owner() AS is_owner));
create policy "live_log_notes_rw" on public.live_log_notes for all to public
  using (((client_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_owner() AS is_owner) OR coach_works_with_client(client_id)))
  with check (((author_id = ( SELECT auth.uid() AS uid)) AND ((client_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_owner() AS is_owner) OR coach_works_with_client(client_id))));
create policy "trainers_delete_owner_only" on public.trainers for delete to public
  using ((current_user_role() = 'owner'::text));
create policy "trainers_insert_self_or_owner" on public.trainers for insert to public
  with check (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = 'owner'::text)));
create policy "trainers_select_authenticated" on public.trainers for select to public
  using ((( SELECT auth.role() AS role) = 'authenticated'::text));
create policy "trainers_update_self_or_owner" on public.trainers for update to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = 'owner'::text)))
  with check (((profile_id = ( SELECT auth.uid() AS uid)) OR (( SELECT current_user_role() AS current_user_role) = 'owner'::text)));

-- =============================================================================
-- FUNCTION EXECUTE GRANTS (exact from live proacl)
-- =============================================================================
revoke all on function public.current_user_role() from public, anon, authenticated;
grant execute on function public.current_user_role() to authenticated, service_role;
revoke all on function public.is_owner() from public, anon, authenticated;
grant execute on function public.is_owner() to authenticated, service_role;
revoke all on function public.is_coach() from public, anon, authenticated;
grant execute on function public.is_coach() to authenticated, service_role;
revoke all on function public.is_staff() from public, anon, authenticated;
grant execute on function public.is_staff() to authenticated, service_role;
revoke all on function public.has_coach_permission(p_uid uuid, p_perm text) from public, anon, authenticated;
grant execute on function public.has_coach_permission(p_uid uuid, p_perm text) to authenticated, service_role;
revoke all on function public.coach_works_with_client(p_client uuid) from public, anon, authenticated;
grant execute on function public.coach_works_with_client(p_client uuid) to authenticated, service_role;
revoke all on function public.client_records_copy_tips() from public, anon, authenticated;
grant execute on function public.client_records_copy_tips() to service_role;
revoke all on function public.protect_challenge_badges() from public, anon, authenticated;
grant execute on function public.protect_challenge_badges() to service_role;
revoke all on function public.client_records_preserve_signatures() from public, anon, authenticated;
grant execute on function public.client_records_preserve_signatures() to service_role;
revoke all on function public.client_records_stamp_measurement() from public, anon, authenticated;
grant execute on function public.client_records_stamp_measurement() to service_role;
revoke all on function public.client_records_stamp_swap() from public, anon, authenticated;
grant execute on function public.client_records_stamp_swap() to service_role;
revoke all on function public.prevent_client_ai_draft_self_approve() from public, anon, authenticated;
grant execute on function public.prevent_client_ai_draft_self_approve() to service_role;
revoke all on function public.bookings_set_updated_at() from public, anon, authenticated;
grant execute on function public.bookings_set_updated_at() to service_role;
revoke all on function public.upsert_live_set(p_client uuid, p_date date, p_day text, p_program text, p_exercise text, p_set integer, p_field text, p_value numeric, p_at timestamp with time zone) from public, anon, authenticated;
grant execute on function public.upsert_live_set(p_client uuid, p_date date, p_day text, p_program text, p_exercise text, p_set integer, p_field text, p_value numeric, p_at timestamp with time zone) to authenticated, service_role;
revoke all on function public.append_workout_log(p_client uuid, p_entry jsonb) from public, anon, authenticated;
grant execute on function public.append_workout_log(p_client uuid, p_entry jsonb) to authenticated, service_role;
revoke all on function public.patch_client_record(p_client uuid, p_patch jsonb) from public, anon, authenticated;
grant execute on function public.patch_client_record(p_client uuid, p_patch jsonb) to authenticated, service_role;
revoke all on function public.start_live_day(p_client uuid, p_date date, p_day text, p_program text, p_role text, p_trainer uuid) from public, anon, authenticated;
grant execute on function public.start_live_day(p_client uuid, p_date date, p_day text, p_program text, p_role text, p_trainer uuid) to authenticated, service_role;
revoke all on function public.end_live_logs(p_client uuid, p_date date, p_day text) from public, anon, authenticated;
grant execute on function public.end_live_logs(p_client uuid, p_date date, p_day text) to authenticated, service_role;
revoke all on function public.end_open_live_days(p_client uuid) from public, anon, authenticated;
grant execute on function public.end_open_live_days(p_client uuid) to authenticated, service_role;
revoke all on function public.close_stale_live_days(p_idle interval) from public, anon, authenticated;
grant execute on function public.close_stale_live_days(p_idle interval) to service_role;
revoke all on function public.close_recent_expired_session_runs() from public, anon, authenticated;
grant execute on function public.close_recent_expired_session_runs() to authenticated, service_role;
revoke all on function public.booking_balance_allowed(uuid, text) from public, anon;
grant execute on function public.booking_balance_allowed(uuid, text) to authenticated, service_role;

-- =============================================================================
-- REALTIME PUBLICATION (exact tables from live supabase_realtime)
-- =============================================================================
create publication supabase_realtime for table public.bookings, public.client_records, public.clients, public.live_log_notes, public.live_set_logs, public.platform_settings, public.session_runs;
