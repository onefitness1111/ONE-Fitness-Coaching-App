-- STAGED. Do not run against live Supabase unless the owner asks.
-- Additive watch tables and functions. Legacy upsert_live_set, append_workout_log,
-- and end_live_logs keep their current behavior when no watch attempt is open.
-- When a watch attempt is open, those legacy callers also update the shared attempt.

create table if not exists public.watch_live_sets (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.profiles(id) on delete cascade,
  log_date date not null,
  day_id text not null,
  program_id text,
  exercise_name text not null,
  set_num integer not null,
  attempt_id text not null,
  reps integer,
  reps_at timestamptz,
  reps_cleared boolean not null default false,
  weight numeric,
  weight_at timestamptz,
  weight_cleared boolean not null default false,
  time_text text,
  time_at timestamptz,
  time_cleared boolean not null default false,
  distance_text text,
  distance_at timestamptz,
  distance_cleared boolean not null default false,
  revision integer not null default 0,
  updated_at timestamptz not null default now(),
  ended_at timestamptz,
  unique (client_id, log_date, day_id, exercise_name, set_num, attempt_id)
);

create table if not exists public.watch_attempt_runs (
  client_id uuid not null,
  log_date date not null,
  day_id text not null,
  attempt_id text not null,
  updated_at timestamptz not null default now(),
  ended_at timestamptz,
  primary key (client_id, log_date, day_id)
);

alter table public.watch_attempt_runs add column if not exists ended_at timestamptz;

alter table public.watch_live_sets enable row level security;
alter table public.watch_attempt_runs enable row level security;

drop policy if exists watch_live_sets_rw on public.watch_live_sets;
create policy watch_live_sets_rw on public.watch_live_sets
  for all using (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or public.coach_works_with_client(client_id)
  )
  with check (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or public.coach_works_with_client(client_id)
  );

grant select on public.watch_live_sets, public.watch_attempt_runs to authenticated, service_role;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (
       select 1 from pg_publication_tables
        where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'watch_live_sets'
     ) then
    alter publication supabase_realtime add table public.watch_live_sets;
  end if;
end $$;

create or replace function public.watch_sync_capability()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$ select true $$;

create or replace function public.watch_parse_ts(p text)
returns timestamptz
language plpgsql
immutable
as $$
begin
  if p is null or btrim(p) = '' then return null; end if;
  return p::timestamptz;
exception when others then
  return null;
end;
$$;

create or replace function public.watch_field_absent(p_set jsonb, p_field text)
returns boolean
language sql
immutable
as $$
  select p_set is null
      or not (p_set ? p_field)
      or p_set->p_field = 'null'::jsonb
      or coalesce(p_set->>p_field, '') = '';
$$;

create or replace function public.watch_field_stamp_key(p_field text)
returns text
language sql
immutable
as $$
  select case p_field
    when 'completedReps' then 'repsAt'
    when 'completedWeight' then 'weightAt'
    when 'completedTime' then 'timeAt'
    when 'completedDistance' then 'distanceAt'
    when 'firstSideReps' then 'firstSideRepsAt'
    when 'otherSideReps' then 'otherSideRepsAt'
    when 'firstSideWeight' then 'firstSideWeightAt'
    when 'otherSideWeight' then 'otherSideWeightAt'
    when 'firstSideTime' then 'firstSideTimeAt'
    when 'otherSideTime' then 'otherSideTimeAt'
    else p_field || 'At'
  end;
$$;

create or replace function public.watch_field_cleared(p_set jsonb, p_field text)
returns boolean
language sql
immutable
as $$
  select coalesce(p_set->>'cleared', '') in ('true', 't')
      or coalesce(p_set->'clearedFields', '[]'::jsonb) ? p_field
      or (
        p_set ? p_field
        and (p_set->p_field = 'null'::jsonb or coalesce(p_set->>p_field, '') = '')
        and public.watch_parse_ts(coalesce(p_set->>public.watch_field_stamp_key(p_field), p_set->>'setLoggedAt')) is not null
      );
$$;

create or replace function public.merge_workout_set(p_old jsonb, p_new jsonb)
returns jsonb
language plpgsql
immutable
as $$
declare
  merged jsonb;
  field text;
  stamp_key text;
  old_at timestamptz;
  new_at timestamptz;
  old_set_at timestamptz;
  new_set_at timestamptz;
  fields text[] := array[
    'completedReps', 'completedWeight', 'completedTime', 'completedDistance',
    'firstSideReps', 'otherSideReps', 'firstSideWeight', 'otherSideWeight',
    'firstSideTime', 'otherSideTime'
  ];
begin
  if p_old is null then return p_new; end if;
  if p_new is null then return p_old; end if;
  old_set_at := public.watch_parse_ts(p_old->>'setLoggedAt');
  new_set_at := public.watch_parse_ts(p_new->>'setLoggedAt');
  merged := p_old;

  foreach field in array fields loop
    stamp_key := public.watch_field_stamp_key(field);
    old_at := coalesce(public.watch_parse_ts(p_old->>stamp_key), old_set_at);
    new_at := coalesce(public.watch_parse_ts(p_new->>stamp_key), new_set_at);

    if public.watch_field_cleared(p_new, field) then
      if old_at is null or new_at is null or new_at >= old_at then
        merged := jsonb_set(merged, array[field], 'null'::jsonb, true);
        if p_new ? stamp_key then
          merged := jsonb_set(merged, array[stamp_key], p_new->stamp_key, true);
        elsif p_new ? 'setLoggedAt' then
          merged := jsonb_set(merged, array[stamp_key], p_new->'setLoggedAt', true);
        end if;
      end if;
      continue;
    end if;

    if not (p_new ? field) or public.watch_field_absent(p_new, field) then
      if public.watch_field_absent(merged, field) and not public.watch_field_absent(p_old, field) then
        merged := jsonb_set(merged, array[field], p_old->field, true);
      end if;
      continue;
    end if;

    if public.watch_field_absent(p_old, field)
       or old_at is null
       or new_at is null
       or new_at >= old_at then
      merged := jsonb_set(merged, array[field], p_new->field, true);
      if p_new ? stamp_key then
        merged := jsonb_set(merged, array[stamp_key], p_new->stamp_key, true);
      end if;
    end if;
  end loop;

  if new_set_at is not null and (old_set_at is null or new_set_at >= old_set_at) then
    merged := jsonb_set(merged, '{setLoggedAt}', p_new->'setLoggedAt', true);
  end if;
  if p_new ? 'completed' and (new_set_at is null or old_set_at is null or new_set_at >= old_set_at) then
    merged := jsonb_set(merged, '{completed}', p_new->'completed', true);
  end if;
  if coalesce(p_new->>'cleared', '') in ('true', 't')
     and (old_set_at is null or new_set_at is null or new_set_at >= old_set_at) then
    merged := jsonb_set(merged, '{completed}', 'false'::jsonb, true);
  end if;
  if p_new ? 'clearedFields' then
    merged := jsonb_set(merged, '{clearedFields}', p_new->'clearedFields', true);
  end if;
  return merged;
end;
$$;

create or replace function public.merge_workout_log(p_old jsonb, p_new jsonb)
returns jsonb
language plpgsql
immutable
as $$
declare
  merged jsonb := p_new;
  old_ex jsonb;
  new_ex jsonb;
  out_ex jsonb := '[]'::jsonb;
  old_set jsonb;
  new_set jsonb;
  out_sets jsonb;
  i int;
  j int;
  used boolean[];
  old_rounds int;
  new_rounds int;
begin
  if p_old is null then return p_new; end if;
  if p_new->'exercises' is null or jsonb_typeof(p_new->'exercises') <> 'array' then
    return p_new;
  end if;
  used := array_fill(false, array[greatest(jsonb_array_length(coalesce(p_old->'exercises', '[]'::jsonb)), 1)]);
  for i in 0 .. jsonb_array_length(p_new->'exercises') - 1 loop
    new_ex := p_new->'exercises'->i;
    old_ex := null;
    if i < jsonb_array_length(coalesce(p_old->'exercises', '[]'::jsonb))
       and not used[i + 1]
       and p_old->'exercises'->i->>'name' = new_ex->>'name' then
      old_ex := p_old->'exercises'->i;
      used[i + 1] := true;
    else
      for j in 0 .. jsonb_array_length(coalesce(p_old->'exercises', '[]'::jsonb)) - 1 loop
        if not used[j + 1]
           and ((new_ex->>'exerciseId' is not null and p_old->'exercises'->j->>'exerciseId' = new_ex->>'exerciseId')
                or p_old->'exercises'->j->>'name' = new_ex->>'name') then
          old_ex := p_old->'exercises'->j;
          used[j + 1] := true;
          exit;
        end if;
      end loop;
    end if;
    if old_ex is null then
      out_ex := out_ex || jsonb_build_array(new_ex);
      continue;
    end if;
    out_sets := '[]'::jsonb;
    for j in 0 .. jsonb_array_length(coalesce(new_ex->'sets', '[]'::jsonb)) - 1 loop
      new_set := new_ex->'sets'->j;
      old_set := null;
      for i in 0 .. jsonb_array_length(coalesce(old_ex->'sets', '[]'::jsonb)) - 1 loop
        if (old_ex->'sets'->i->>'setNum') = (new_set->>'setNum') then
          old_set := old_ex->'sets'->i;
          exit;
        end if;
      end loop;
      out_sets := out_sets || jsonb_build_array(public.merge_workout_set(old_set, new_set));
    end loop;
    for j in 0 .. jsonb_array_length(coalesce(old_ex->'sets', '[]'::jsonb)) - 1 loop
      old_set := old_ex->'sets'->j;
      if not exists (
        select 1 from jsonb_array_elements(out_sets) s where s->>'setNum' = old_set->>'setNum'
      ) then
        out_sets := out_sets || jsonb_build_array(old_set);
      end if;
    end loop;
    old_rounds := nullif(old_ex->>'roundsCompleted', '')::int;
    new_rounds := nullif(new_ex->>'roundsCompleted', '')::int;
    new_ex := jsonb_set(new_ex, '{sets}', out_sets);
    if coalesce(p_new->>'watchShared', '') in ('true', 't')
       and (old_rounds is not null or new_rounds is not null) then
      new_ex := jsonb_set(new_ex, '{roundsCompleted}', to_jsonb(greatest(coalesce(old_rounds, 0), coalesce(new_rounds, 0))), true);
    end if;
    out_ex := out_ex || jsonb_build_array(new_ex);
  end loop;
  for j in 0 .. jsonb_array_length(coalesce(p_old->'exercises', '[]'::jsonb)) - 1 loop
    if not used[j + 1] then
      out_ex := out_ex || jsonb_build_array(p_old->'exercises'->j);
    end if;
  end loop;
  return jsonb_set(merged, '{exercises}', out_ex) - 'watchShared';
end;
$$;

create or replace function public.watch_open_attempt_id(p_client uuid, p_date date, p_day text)
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select attempt_id from public.watch_attempt_runs
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null
$$;

create or replace function public.append_watch_workout_log(p_client uuid, p_entry jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  row_data jsonb;
  logs jsonb;
  entry_id text;
  i int;
  found boolean := false;
  saved jsonb;
  open_attempt text;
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

  open_attempt := public.watch_open_attempt_id(
    p_client,
    coalesce((p_entry->>'date')::date, current_date),
    coalesce(p_entry->>'dayId', '')
  );
  if open_attempt is not null then
    p_entry := jsonb_set(p_entry, '{id}', to_jsonb(open_attempt), true);
    p_entry := jsonb_set(p_entry, '{watchShared}', 'true'::jsonb, true);
  end if;

  insert into public.client_records (profile_id, data)
  values (p_client, '{}'::jsonb)
  on conflict (profile_id) do nothing;

  select data into row_data from public.client_records where profile_id = p_client for update;
  logs := coalesce(row_data->'workoutLogs', '[]'::jsonb);
  if jsonb_typeof(logs) <> 'array' then logs := '[]'::jsonb; end if;
  entry_id := p_entry->>'id';
  for i in 0 .. jsonb_array_length(logs) - 1 loop
    if logs->i->>'id' = entry_id then
      if coalesce(p_entry->>'watchShared', '') in ('true', 't') then
        saved := public.merge_workout_log(logs->i, p_entry);
      else
        saved := p_entry - 'watchShared';
      end if;
      logs := jsonb_set(logs, array[i::text], saved);
      found := true;
      exit;
    end if;
  end loop;
  if not found then
    saved := p_entry - 'watchShared';
    logs := logs || jsonb_build_array(saved);
  end if;
  update public.client_records
     set data = jsonb_set(coalesce(row_data, '{}'::jsonb), '{workoutLogs}', logs, true)
   where profile_id = p_client;
  return saved;
end;
$$;

create or replace function public.watch_mirror_legacy_set(
  p_client uuid, p_date date, p_day text, p_program text, p_exercise text, p_set integer,
  p_field text, p_value numeric, p_at timestamptz
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if p_field not in ('reps', 'weight') then
    return;
  end if;
  insert into public.live_set_logs (client_id, log_date, day_id, program_id, exercise_name, set_num, attempt_id)
  values (p_client, p_date, p_day, p_program, p_exercise, p_set, public.watch_open_attempt_id(p_client, p_date, p_day))
  on conflict (client_id, log_date, day_id, exercise_name, set_num) do nothing;

  if p_field = 'reps' then
    update public.live_set_logs
       set reps = case when p_value is null then null else p_value::int end,
           reps_at = p_at, reps_by = auth.uid(), updated_at = now(), ended_at = null
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and (p_program is null or program_id is null or program_id = p_program)
       and (reps_at is null or reps_at < p_at);
  else
    update public.live_set_logs
       set weight = p_value, weight_at = p_at, weight_by = auth.uid(), updated_at = now(), ended_at = null
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and (p_program is null or program_id is null or program_id = p_program)
       and (weight_at is null or weight_at < p_at);
  end if;
end;
$$;

create or replace function public.upsert_watch_live_set(
  p_client uuid,
  p_date date,
  p_day text,
  p_program text,
  p_exercise text,
  p_set integer,
  p_field text,
  p_value numeric,
  p_at timestamptz,
  p_attempt text,
  p_text text default null,
  p_cleared boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  saved public.watch_live_sets%rowtype;
  applied boolean := false;
begin
  if auth.uid() is null
     or (auth.uid() is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;
  if coalesce(p_attempt, '') = '' then
    raise exception 'A watch attempt is required.';
  end if;
  if p_field not in ('reps', 'weight', 'time', 'distance') then
    raise exception 'unknown field %', p_field;
  end if;

  insert into public.watch_attempt_runs (client_id, log_date, day_id, attempt_id, ended_at)
  values (p_client, p_date, p_day, p_attempt, null)
  on conflict (client_id, log_date, day_id)
  do update set attempt_id = excluded.attempt_id, ended_at = null, updated_at = now();

  insert into public.watch_live_sets (
    client_id, log_date, day_id, program_id, exercise_name, set_num, attempt_id,
    reps, reps_at, weight, weight_at
  )
  select s.client_id, s.log_date, s.day_id, s.program_id, s.exercise_name, s.set_num, p_attempt,
         s.reps, s.reps_at, s.weight, s.weight_at
    from public.live_set_logs s
   where s.client_id = p_client and s.log_date = p_date and s.day_id = p_day
     and s.ended_at is null
     and s.exercise_name not in ('__day_started_coach__', '__day_started_client__')
  on conflict (client_id, log_date, day_id, exercise_name, set_num, attempt_id) do nothing;

  insert into public.watch_live_sets (client_id, log_date, day_id, program_id, exercise_name, set_num, attempt_id)
  values (p_client, p_date, p_day, p_program, p_exercise, p_set, p_attempt)
  on conflict (client_id, log_date, day_id, exercise_name, set_num, attempt_id) do nothing;

  if p_field = 'reps' then
    update public.watch_live_sets
       set reps = case when p_cleared or p_value is null then null else p_value::int end,
           reps_cleared = p_cleared or p_value is null,
           reps_at = p_at, revision = revision + 1, updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set and attempt_id = p_attempt
       and (p_program is null or program_id is null or program_id = p_program)
       and (reps_at is null or reps_at < p_at);
  elsif p_field = 'weight' then
    update public.watch_live_sets
       set weight = case when p_cleared then null else p_value end,
           weight_cleared = p_cleared or p_value is null,
           weight_at = p_at, revision = revision + 1, updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set and attempt_id = p_attempt
       and (p_program is null or program_id is null or program_id = p_program)
       and (weight_at is null or weight_at < p_at);
  elsif p_field = 'time' then
    update public.watch_live_sets
       set time_text = case when p_cleared then null else p_text end,
           time_cleared = p_cleared or coalesce(p_text, '') = '',
           time_at = p_at, revision = revision + 1, updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set and attempt_id = p_attempt
       and (p_program is null or program_id is null or program_id = p_program)
       and (time_at is null or time_at < p_at);
  else
    update public.watch_live_sets
       set distance_text = case when p_cleared then null else p_text end,
           distance_cleared = p_cleared or coalesce(p_text, '') = '',
           distance_at = p_at, revision = revision + 1, updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set and attempt_id = p_attempt
       and (p_program is null or program_id is null or program_id = p_program)
       and (distance_at is null or distance_at < p_at);
  end if;
  applied := found;

  if applied and p_field in ('reps', 'weight') then
    perform public.watch_mirror_legacy_set(
      p_client, p_date, p_day, p_program, p_exercise, p_set, p_field,
      case when p_cleared then null else p_value end, p_at
    );
  end if;

  select * into saved from public.watch_live_sets
   where client_id = p_client and log_date = p_date and day_id = p_day
     and exercise_name = p_exercise and set_num = p_set and attempt_id = p_attempt;
  return jsonb_build_object(
    'applied', applied,
    'revision', saved.revision,
    'attempt_id', saved.attempt_id,
    'reps', saved.reps,
    'weight', saved.weight,
    'time_text', saved.time_text,
    'distance_text', saved.distance_text,
    'reps_at', saved.reps_at,
    'weight_at', saved.weight_at,
    'time_at', saved.time_at,
    'distance_at', saved.distance_at,
    'reps_cleared', saved.reps_cleared,
    'weight_cleared', saved.weight_cleared,
    'time_cleared', saved.time_cleared,
    'distance_cleared', saved.distance_cleared
  );
end;
$$;

create or replace function public.watch_upsert_own_set(
  p_date date, p_day text, p_program text, p_exercise text, p_set integer,
  p_field text, p_value numeric, p_at timestamptz, p_attempt text,
  p_text text default null, p_cleared boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null or coalesce(public.current_user_role(), '') <> 'client' then
    raise exception 'Not allowed.';
  end if;
  return public.upsert_watch_live_set(
    auth.uid(), p_date, p_day, p_program, p_exercise, p_set, p_field, p_value, p_at, p_attempt, p_text, p_cleared
  );
end;
$$;

create or replace function public.watch_append_own_log(p_entry jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  saved jsonb;
begin
  if auth.uid() is null or coalesce(public.current_user_role(), '') <> 'client' then
    raise exception 'Not allowed.';
  end if;
  saved := public.append_watch_workout_log(auth.uid(), p_entry);
  update public.watch_attempt_runs
     set ended_at = now(), updated_at = now()
   where client_id = auth.uid()
     and log_date = coalesce((p_entry->>'date')::date, current_date)
     and day_id = coalesce(p_entry->>'dayId', '')
     and ended_at is null;
  update public.watch_live_sets
     set ended_at = now()
   where client_id = auth.uid()
     and log_date = coalesce((p_entry->>'date')::date, current_date)
     and day_id = coalesce(p_entry->>'dayId', '')
     and ended_at is null;
  return saved;
end;
$$;

create or replace function public.watch_open_attempt(p_client uuid, p_date date, p_day text)
returns text
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null
     or (auth.uid() is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;
  return public.watch_open_attempt_id(p_client, p_date, p_day);
end;
$$;

-- Legacy callers stay identical when no watch attempt is open.
create or replace function public.upsert_live_set(p_client uuid, p_date date, p_day text, p_program text, p_exercise text, p_set integer, p_field text, p_value numeric, p_at timestamp with time zone)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  open_attempt text;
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

  open_attempt := public.watch_open_attempt_id(p_client, p_date, p_day);
  if open_attempt is not null then
    perform public.upsert_watch_live_set(
      p_client, p_date, p_day, p_program, p_exercise, p_set, p_field, p_value, p_at, open_attempt, null, p_value is null
    );
  end if;
end;
$$;

create or replace function public.append_workout_log(p_client uuid, p_entry jsonb)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  row_data jsonb;
  logs jsonb;
  entry_id text;
  i int;
  found boolean := false;
  open_attempt text;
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

  open_attempt := public.watch_open_attempt_id(
    p_client,
    coalesce((p_entry->>'date')::date, current_date),
    coalesce(p_entry->>'dayId', '')
  );
  if open_attempt is not null then
    perform public.append_watch_workout_log(p_client, p_entry);
    return;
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
$$;

create or replace function public.end_live_logs(p_client uuid, p_date date, p_day text default null::text)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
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
    update public.watch_live_sets set ended_at = now()
     where client_id = p_client and log_date = p_date and ended_at is null;
    update public.watch_attempt_runs set ended_at = now(), updated_at = now()
     where client_id = p_client and log_date = p_date and ended_at is null;
    return;
  end if;
  update public.live_set_logs set ended_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null;
  update public.live_day_runs set ended_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null;
  update public.watch_live_sets set ended_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null;
  update public.watch_attempt_runs set ended_at = now(), updated_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null;
end;
$$;

revoke all on function public.watch_sync_capability() from public, anon;
grant execute on function public.watch_sync_capability() to authenticated, service_role;
revoke all on function public.watch_parse_ts(text) from public, anon;
grant execute on function public.watch_parse_ts(text) to authenticated, service_role;
revoke all on function public.watch_field_absent(jsonb, text) from public, anon;
grant execute on function public.watch_field_absent(jsonb, text) to authenticated, service_role;
revoke all on function public.watch_field_stamp_key(text) from public, anon;
grant execute on function public.watch_field_stamp_key(text) to authenticated, service_role;
revoke all on function public.watch_field_cleared(jsonb, text) from public, anon;
grant execute on function public.watch_field_cleared(jsonb, text) to authenticated, service_role;
revoke all on function public.merge_workout_set(jsonb, jsonb) from public, anon;
grant execute on function public.merge_workout_set(jsonb, jsonb) to authenticated, service_role;
revoke all on function public.merge_workout_log(jsonb, jsonb) from public, anon;
grant execute on function public.merge_workout_log(jsonb, jsonb) to authenticated, service_role;
revoke all on function public.watch_open_attempt_id(uuid, date, text) from public, anon;
revoke all on function public.watch_mirror_legacy_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) from public, anon;
revoke all on function public.append_watch_workout_log(uuid, jsonb) from public, anon;
grant execute on function public.append_watch_workout_log(uuid, jsonb) to authenticated, service_role;
revoke all on function public.upsert_watch_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon;
grant execute on function public.upsert_watch_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) to authenticated, service_role;
revoke all on function public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon;
grant execute on function public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) to authenticated, service_role;
revoke all on function public.watch_append_own_log(jsonb) from public, anon;
grant execute on function public.watch_append_own_log(jsonb) to authenticated, service_role;
revoke all on function public.watch_open_attempt(uuid, date, text) from public, anon;
grant execute on function public.watch_open_attempt(uuid, date, text) to authenticated, service_role;
revoke all on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) from public, anon;
grant execute on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) to authenticated, service_role;
revoke all on function public.append_workout_log(uuid, jsonb) from public, anon;
grant execute on function public.append_workout_log(uuid, jsonb) to authenticated, service_role;
revoke all on function public.end_live_logs(uuid, date, text) from public, anon;
grant execute on function public.end_live_logs(uuid, date, text) to authenticated, service_role;
