-- Built directly from live Supabase rivhgutksyddeckieknc catalog (PostgreSQL 17.6)
-- Production default privileges grant EXECUTE on new public functions, and
-- table rights, to anon and authenticated. The migration must revoke those.
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;

do $$ begin create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
do $$ begin create role service_role nologin; exception when duplicate_object then null; end $$;

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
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

create index live_day_runs_open_idx on public.live_day_runs using btree (client_id) where (ended_at is null);
create unique index live_day_runs_open_uniq on public.live_day_runs using btree (client_id, log_date, day_id) where (ended_at is null);
create index live_set_logs_attempt_idx on public.live_set_logs using btree (client_id, log_date, program_id, day_id, attempt_id);
create index live_set_logs_client_idx on public.live_set_logs using btree (client_id, log_date);
create index live_set_logs_recent_idx on public.live_set_logs using btree (updated_at);

alter table public.client_records enable row level security;
alter table public.live_day_runs enable row level security;
alter table public.live_set_logs enable row level security;

grant all on public.client_records, public.live_day_runs, public.live_set_logs to anon, authenticated, service_role;
grant usage on schema public, auth, extensions to anon, authenticated, service_role;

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

CREATE TRIGGER client_records_copy_tips BEFORE INSERT OR UPDATE OF data ON client_records FOR EACH ROW EXECUTE FUNCTION client_records_copy_tips();
CREATE TRIGGER protect_challenge_badges BEFORE INSERT OR UPDATE ON client_records FOR EACH ROW EXECUTE FUNCTION protect_challenge_badges();
CREATE TRIGGER trg_client_records_preserve_signatures BEFORE INSERT OR UPDATE ON client_records FOR EACH ROW EXECUTE FUNCTION client_records_preserve_signatures();
CREATE TRIGGER trg_client_records_stamp_measurement BEFORE INSERT OR UPDATE ON client_records FOR EACH ROW EXECUTE FUNCTION client_records_stamp_measurement();
CREATE TRIGGER trg_client_records_stamp_swap BEFORE INSERT OR UPDATE ON client_records FOR EACH ROW EXECUTE FUNCTION client_records_stamp_swap();
CREATE TRIGGER trg_prevent_client_ai_draft_self_approve BEFORE UPDATE ON client_records FOR EACH ROW EXECUTE FUNCTION prevent_client_ai_draft_self_approve();

create policy client_records_select_self_or_staff on public.client_records
  for select using ((profile_id = (select auth.uid())) or ((select current_user_role()) = any (array['coach'::text, 'owner'::text])));
create policy client_records_update_self_or_staff on public.client_records
  for update using ((profile_id = (select auth.uid())) or ((select current_user_role()) = any (array['coach'::text, 'owner'::text])))
  with check ((profile_id = (select auth.uid())) or ((select current_user_role()) = any (array['coach'::text, 'owner'::text])));
create policy client_records_upsert_self_or_staff on public.client_records
  for insert with check ((profile_id = (select auth.uid())) or ((select current_user_role()) = any (array['coach'::text, 'owner'::text])));
create policy live_day_runs_rw on public.live_day_runs
  for all using ((client_id = (select auth.uid())) or (select is_owner()) or coach_works_with_client(client_id))
  with check ((client_id = (select auth.uid())) or (select is_owner()) or coach_works_with_client(client_id));
create policy live_set_logs_rw on public.live_set_logs
  for all using ((client_id = (select auth.uid())) or (select is_owner()) or coach_works_with_client(client_id))
  with check ((client_id = (select auth.uid())) or (select is_owner()) or coach_works_with_client(client_id));

-- Exact live function ACLs
revoke all on function public.current_user_role() from public, anon;
grant execute on function public.current_user_role() to authenticated, service_role;
revoke all on function public.is_owner() from public, anon;
grant execute on function public.is_owner() to authenticated, service_role;
revoke all on function public.is_coach() from public, anon;
grant execute on function public.is_coach() to authenticated, service_role;
revoke all on function public.is_staff() from public, anon;
grant execute on function public.is_staff() to authenticated, service_role;
revoke all on function public.coach_works_with_client(uuid) from public, anon;
grant execute on function public.coach_works_with_client(uuid) to authenticated, service_role;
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

create publication supabase_realtime for table public.client_records, public.live_set_logs;


-- === Extended from live Supabase rivhgutksyddeckieknc catalog (local3) ===
create table if not exists public.bookings (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null,
  trainer_id uuid not null,
  date date not null,
  slot_min integer not null,
  session_type text not null default 'semi-private',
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
  override_reason text,
  cancelled_at timestamptz,
  cancelled_by uuid,
  cancellation_scope text,
  plan_id text,
  duration_min integer,
  client_started_at timestamptz,
  confirmation_emailed_at timestamptz,
  updated_at timestamptz not null default now(),
  counts_toward_pay boolean not null default true,
  cancel_reason text
);
create index if not exists bookings_client_date_idx on public.bookings (client_id, date);
create index if not exists bookings_trainer_date_idx on public.bookings (trainer_id, date);
create index if not exists bookings_cancelled_at_idx on public.bookings (cancelled_at) where (cancelled_at is not null);
alter table public.bookings enable row level security;
grant select, insert, update, delete on public.bookings to authenticated, service_role;

create table if not exists public.session_runs (
  id uuid primary key default gen_random_uuid(),
  trainer_id uuid not null,
  date date not null,
  slot_min integer not null,
  session_type text not null default 'semi-private',
  location text,
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  created_at timestamptz not null default now(),
  duration_min integer not null default 60
);
create index if not exists session_runs_live_idx on public.session_runs (date, slot_min) where (ended_at is null);
create unique index if not exists session_runs_live_uniq on public.session_runs (trainer_id, date, slot_min) where (ended_at is null);
alter table public.session_runs enable row level security;
grant select, insert, update on public.session_runs to authenticated, service_role;

create table if not exists public.platform_settings (
  id text primary key default 'global',
  location_id uuid,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  updated_by uuid
);
alter table public.platform_settings enable row level security;
grant select, insert, update on public.platform_settings to authenticated, service_role;
insert into public.platform_settings (id, data) values ('global', '{}'::jsonb) on conflict do nothing;

-- Exact live start_live_day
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
  where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null limit 1;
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
$function$;
revoke all on function public.start_live_day(uuid, date, text, text, text, uuid) from public, anon;
grant execute on function public.start_live_day(uuid, date, text, text, text, uuid) to authenticated, service_role;
