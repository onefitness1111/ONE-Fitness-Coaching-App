-- STAGED. Do not run against live Supabase unless the owner asks.
-- Additive only. Leaves the legacy unique constraint, upsert_live_set,
-- append_workout_log, and start_live_day unchanged.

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
  primary key (client_id, log_date, day_id)
);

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

create or replace function public.merge_workout_set(p_old jsonb, p_new jsonb)
returns jsonb
language plpgsql
immutable
as $$
declare
  merged jsonb;
  old_at timestamptz;
  new_at timestamptz;
  field text;
  fields text[] := array[
    'completedReps', 'completedWeight', 'completedTime', 'completedDistance',
    'firstSideReps', 'otherSideReps', 'firstSideWeight', 'otherSideWeight',
    'firstSideTime', 'otherSideTime'
  ];
begin
  if p_old is null then return p_new; end if;
  if p_new is null then return p_old; end if;
  old_at := public.watch_parse_ts(p_old->>'setLoggedAt');
  new_at := public.watch_parse_ts(p_new->>'setLoggedAt');
  -- No stamp means the field was not part of this save. Keep the older set.
  if new_at is null then
    return p_old;
  end if;
  if old_at is not null and new_at < old_at then
    return p_old;
  end if;
  merged := p_new;
  foreach field in array fields loop
    if public.watch_field_absent(p_new, field) and not public.watch_field_absent(p_old, field)
       and coalesce(p_new->>'cleared', '') not in ('true', 't') then
      merged := jsonb_set(merged, array[field], p_old->field, true);
    end if;
  end loop;
  if coalesce(p_new->>'cleared', '') in ('true', 't') then
    merged := jsonb_set(merged, '{completed}', 'false'::jsonb, true);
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
    saved := p_entry - 'watchShared';
    insert into public.client_records (profile_id, data)
    values (p_client, jsonb_build_object('workoutLogs', jsonb_build_array(saved)));
    return saved;
  end if;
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
     set data = jsonb_set(row_data, '{workoutLogs}', logs, true)
   where profile_id = p_client;
  return saved;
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

  insert into public.watch_attempt_runs (client_id, log_date, day_id, attempt_id)
  values (p_client, p_date, p_day, p_attempt)
  on conflict (client_id, log_date, day_id)
  do update set attempt_id = excluded.attempt_id, updated_at = now();

  -- A coach may have logged on the legacy rows before the watch attempt opened.
  insert into public.watch_live_sets (
    client_id, log_date, day_id, program_id, exercise_name, set_num, attempt_id,
    reps, reps_at, weight, weight_at
  )
  select s.client_id, s.log_date, s.day_id, s.program_id, s.exercise_name, s.set_num, p_attempt,
         s.reps, s.reps_at, s.weight, s.weight_at
    from public.live_set_logs s
   where s.client_id = p_client and s.log_date = p_date and s.day_id = p_day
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
       and (reps_at is null or reps_at < p_at);
  elsif p_field = 'weight' then
    update public.watch_live_sets
       set weight = case when p_cleared then null else p_value end,
           weight_cleared = p_cleared or p_value is null,
           weight_at = p_at, revision = revision + 1, updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set and attempt_id = p_attempt
       and (weight_at is null or weight_at < p_at);
  elsif p_field = 'time' then
    update public.watch_live_sets
       set time_text = case when p_cleared then null else p_text end,
           time_cleared = p_cleared or coalesce(p_text, '') = '',
           time_at = p_at, revision = revision + 1, updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set and attempt_id = p_attempt
       and (time_at is null or time_at < p_at);
  else
    update public.watch_live_sets
       set distance_text = case when p_cleared then null else p_text end,
           distance_cleared = p_cleared or coalesce(p_text, '') = '',
           distance_at = p_at, revision = revision + 1, updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set and attempt_id = p_attempt
       and (distance_at is null or distance_at < p_at);
  end if;
  applied := found;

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
    'weight_cleared', saved.weight_cleared
  );
end;
$$;

-- Watch writes are pinned to the token subject. No caller-supplied client id.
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
begin
  if auth.uid() is null or coalesce(public.current_user_role(), '') <> 'client' then
    raise exception 'Not allowed.';
  end if;
  return public.append_watch_workout_log(auth.uid(), p_entry);
end;
$$;

create or replace function public.watch_open_attempt(p_client uuid, p_date date, p_day text)
returns text
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  found text;
begin
  if auth.uid() is null
     or (auth.uid() is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;
  select attempt_id into found from public.watch_attempt_runs
   where client_id = p_client and log_date = p_date and day_id = p_day;
  return found;
end;
$$;

revoke all on function public.watch_sync_capability() from public, anon;
grant execute on function public.watch_sync_capability() to authenticated, service_role;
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
