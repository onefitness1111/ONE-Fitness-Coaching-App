-- STAGED. Do not apply to live Supabase until the owner approves.
-- Backward compatible: existing upsert_live_set and append_workout_log
-- argument lists keep working. New arguments are optional.

alter table public.live_day_runs
  add column if not exists attempt_id text;

alter table public.live_set_logs
  add column if not exists attempt_id text,
  add column if not exists time_text text,
  add column if not exists time_at timestamptz,
  add column if not exists distance_text text,
  add column if not exists distance_at timestamptz,
  add column if not exists revision bigint not null default 0;

alter table public.live_set_logs
  drop constraint if exists live_set_logs_client_id_log_date_day_id_exercise_name_set_n_key;

create unique index if not exists live_set_logs_legacy_uidx
  on public.live_set_logs (client_id, log_date, day_id, exercise_name, set_num)
  where attempt_id is null;

create unique index if not exists live_set_logs_attempt_uidx
  on public.live_set_logs (client_id, log_date, day_id, exercise_name, set_num, attempt_id)
  where attempt_id is not null;

drop function if exists public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamp with time zone);

create or replace function public.upsert_live_set(
  p_client uuid,
  p_date date,
  p_day text,
  p_program text,
  p_exercise text,
  p_set integer,
  p_field text,
  p_value numeric,
  p_at timestamp with time zone,
  p_attempt text default null,
  p_text text default null
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_attempt text := p_attempt;
begin
  if auth.uid() is null
     or (
       auth.uid() is distinct from p_client
       and not coalesce(public.is_owner(), false)
       and not coalesce(public.coach_works_with_client(p_client), false)
     ) then
    raise exception 'Not allowed.';
  end if;
  if p_field not in ('reps', 'weight', 'time', 'distance') then
    raise exception 'unknown field %', p_field;
  end if;

  -- A coach or an older phone omits p_attempt. If this day already has an
  -- open watch-shared attempt, write that attempt so live sync stays together.
  if v_attempt is null then
    select r.attempt_id into v_attempt
      from public.live_day_runs r
     where r.client_id = p_client
       and r.log_date = p_date
       and r.day_id = p_day
       and r.ended_at is null
       and r.attempt_id is not null
     order by r.started_at desc
     limit 1;
  end if;

  if v_attempt is null then
    insert into public.live_set_logs (client_id, log_date, day_id, program_id, exercise_name, set_num)
    values (p_client, p_date, p_day, p_program, p_exercise, p_set)
    on conflict (client_id, log_date, day_id, exercise_name, set_num) where attempt_id is null
    do nothing;
  else
    insert into public.live_set_logs (client_id, log_date, day_id, program_id, exercise_name, set_num, attempt_id)
    values (p_client, p_date, p_day, p_program, p_exercise, p_set, v_attempt)
    on conflict (client_id, log_date, day_id, exercise_name, set_num, attempt_id) where attempt_id is not null
    do nothing;
  end if;

  if p_field = 'reps' then
    update public.live_set_logs
       set reps = case when p_value is null then null else p_value::int end,
           reps_at = p_at,
           reps_by = auth.uid(),
           revision = revision + 1,
           updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and attempt_id is not distinct from v_attempt
       and (p_program is null or program_id is null or program_id = p_program)
       and (reps_at is null or reps_at < p_at);
  elsif p_field = 'weight' then
    update public.live_set_logs
       set weight = p_value,
           weight_at = p_at,
           weight_by = auth.uid(),
           revision = revision + 1,
           updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and attempt_id is not distinct from v_attempt
       and (p_program is null or program_id is null or program_id = p_program)
       and (weight_at is null or weight_at < p_at);
  elsif p_field = 'time' then
    update public.live_set_logs
       set time_text = p_text,
           time_at = p_at,
           revision = revision + 1,
           updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and attempt_id is not distinct from v_attempt
       and (time_at is null or time_at < p_at);
  else
    update public.live_set_logs
       set distance_text = p_text,
           distance_at = p_at,
           revision = revision + 1,
           updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and attempt_id is not distinct from v_attempt
       and (distance_at is null or distance_at < p_at);
  end if;
end;
$$;

create or replace function public.append_workout_log(p_client uuid, p_entry jsonb)
returns void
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
  existing jsonb;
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
    values (p_client, jsonb_build_object('workoutLogs', jsonb_build_array(p_entry - 'watchShared')));
    return;
  end if;

  logs := coalesce(row_data->'workoutLogs', '[]'::jsonb);
  if jsonb_typeof(logs) <> 'array' then
    logs := '[]'::jsonb;
  end if;
  entry_id := p_entry->>'id';
  for i in 0 .. jsonb_array_length(logs) - 1 loop
    if logs->i->>'id' = entry_id then
      existing := logs->i;
      -- Merge only a finish-time save. A later edit omits the flag and replaces,
      -- even when the stored log was finished from a watch.
      if coalesce(p_entry->>'watchShared', '') in ('true', 't') then
        logs := jsonb_set(logs, array[i::text], public.merge_workout_log(existing, p_entry) - 'watchShared');
      else
        logs := jsonb_set(logs, array[i::text], p_entry - 'watchShared');
      end if;
      found := true;
      exit;
    end if;
  end loop;
  if not found then
    logs := logs || jsonb_build_array(p_entry - 'watchShared');
  end if;
  update public.client_records
     set data = jsonb_set(row_data, '{workoutLogs}', logs, true)
   where profile_id = p_client;
end;
$$;

create or replace function public.watch_parse_ts(p text)
returns timestamptz
language plpgsql
immutable
as $$
begin
  if p is null or btrim(p) = '' then
    return null;
  end if;
  return p::timestamptz;
exception when others then
  return null;
end;
$$;

create or replace function public.watch_set_blank(p_set jsonb)
returns boolean
language sql
immutable
as $$
  select coalesce(p_set->>'completed', 'false') not in ('true', 't')
     and coalesce(p_set->>'completedReps', '') = ''
     and coalesce(p_set->>'completedWeight', '') = ''
     and coalesce(p_set->>'completedTime', '') = ''
     and coalesce(p_set->>'completedDistance', '') = ''
     and coalesce(p_set->>'firstSideReps', '') = ''
     and coalesce(p_set->>'otherSideReps', '') = '';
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
    'firstSideTime', 'otherSideTime', 'completed'
  ];
begin
  if p_old is null then
    return p_new;
  end if;
  if p_new is null or public.watch_set_blank(p_new) then
    return p_old;
  end if;
  old_at := public.watch_parse_ts(p_old->>'setLoggedAt');
  new_at := public.watch_parse_ts(p_new->>'setLoggedAt');
  -- A deliberate newer edit, including a clear, replaces the whole set.
  if new_at is not null and (old_at is null or new_at >= old_at)
     and coalesce(p_new->>'completed', 'false') not in ('true', 't')
     and public.watch_set_blank(p_new) is false then
    return p_new;
  end if;
  if new_at is not null and old_at is not null and new_at < old_at then
    merged := p_old;
  else
    merged := p_new;
  end if;
  foreach field in array fields loop
    if (merged->>field) is null and (p_old->>field) is not null
       and (new_at is null or old_at is null or old_at > new_at or (p_new->>field) is null) then
      merged := jsonb_set(merged, array[field], p_old->field, true);
    elsif (p_new->>field) is not null and new_at is not null and (old_at is null or new_at >= old_at) then
      merged := jsonb_set(merged, array[field], p_new->field, true);
    elsif (p_old->>field) is not null and (merged->>field) is null then
      merged := jsonb_set(merged, array[field], p_old->field, true);
    end if;
  end loop;
  if old_at is not null and (new_at is null or old_at > new_at) then
    merged := jsonb_set(merged, '{setLoggedAt}', to_jsonb(p_old->>'setLoggedAt'), true);
  elsif new_at is not null then
    merged := jsonb_set(merged, '{setLoggedAt}', to_jsonb(p_new->>'setLoggedAt'), true);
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
  matched boolean;
  used boolean[];
  old_rounds int;
  new_rounds int;
begin
  if p_old is null then
    return p_new;
  end if;
  if p_new->'exercises' is null or jsonb_typeof(p_new->'exercises') <> 'array' then
    return p_new;
  end if;

  used := array_fill(false, array[greatest(jsonb_array_length(coalesce(p_old->'exercises', '[]'::jsonb)), 1)]);

  for i in 0 .. jsonb_array_length(p_new->'exercises') - 1 loop
    new_ex := p_new->'exercises'->i;
    old_ex := null;
    matched := false;
    -- Same slot wins when the name matches, so a repeated exercise stays distinct.
    if i < jsonb_array_length(coalesce(p_old->'exercises', '[]'::jsonb))
       and p_old->'exercises'->i->>'name' = new_ex->>'name' then
      old_ex := p_old->'exercises'->i;
      used[i + 1] := true;
      matched := true;
    end if;
    if not matched then
      for j in 0 .. jsonb_array_length(coalesce(p_old->'exercises', '[]'::jsonb)) - 1 loop
        if used[j + 1] then
          continue;
        end if;
        if (new_ex->>'exerciseId' is not null and p_old->'exercises'->j->>'exerciseId' = new_ex->>'exerciseId')
           or p_old->'exercises'->j->>'name' = new_ex->>'name' then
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
      matched := false;
      for i in 0 .. jsonb_array_length(out_sets) - 1 loop
        if (out_sets->i->>'setNum') = (old_set->>'setNum') then
          matched := true;
          exit;
        end if;
      end loop;
      if not matched then
        out_sets := out_sets || jsonb_build_array(old_set);
      end if;
    end loop;
    old_rounds := nullif(old_ex->>'roundsCompleted', '')::int;
    new_rounds := nullif(new_ex->>'roundsCompleted', '')::int;
    new_ex := jsonb_set(new_ex, '{sets}', out_sets);
    if old_rounds is not null or new_rounds is not null then
      new_ex := jsonb_set(new_ex, '{roundsCompleted}', to_jsonb(greatest(coalesce(old_rounds, 0), coalesce(new_rounds, 0))), true);
    end if;
    if old_ex ? 'roundsPlanned' and not new_ex ? 'roundsPlanned' then
      new_ex := jsonb_set(new_ex, '{roundsPlanned}', old_ex->'roundsPlanned', true);
    end if;
    out_ex := out_ex || jsonb_build_array(new_ex);
  end loop;

  for j in 0 .. jsonb_array_length(coalesce(p_old->'exercises', '[]'::jsonb)) - 1 loop
    if not used[j + 1] then
      out_ex := out_ex || jsonb_build_array(p_old->'exercises'->j);
    end if;
  end loop;
  merged := jsonb_set(merged, '{exercises}', out_ex);
  return merged - 'watchShared';
end;
$$;

-- start_live_day used the old unique constraint name. After that constraint
-- is dropped, the marker insert must target the legacy partial index.
drop function if exists public.start_live_day(uuid, date, text, text, text, uuid);

create or replace function public.start_live_day(
  p_client uuid, p_date date, p_day text, p_program text, p_role text, p_trainer uuid,
  p_attempt text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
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
    if nullif(p_attempt, '') is not null then
      update public.live_day_runs
         set attempt_id = coalesce(attempt_id, p_attempt)
       where id = existing;
    end if;
    return existing;
  end if;

  insert into public.live_day_runs (
    client_id, log_date, day_id, program_id, started_by, started_role, trainer_id, attempt_id
  ) values (
    p_client, p_date, p_day, p_program, auth.uid(), p_role, p_trainer, nullif(p_attempt, '')
  ) returning id into new_id;

  marker := case when p_role = 'client' then '__day_started_client__' else '__day_started_coach__' end;
  insert into public.live_set_logs (
    client_id, log_date, day_id, program_id, exercise_name, set_num, reps, reps_at, reps_by
  ) values (
    p_client, p_date, p_day, p_program, marker, 0, 0, now(), auth.uid()
  )
  on conflict (client_id, log_date, day_id, exercise_name, set_num) where attempt_id is null
  do update set ended_at = null, updated_at = now(), reps_at = now(), reps_by = auth.uid();

  return new_id;
end;
$$;

create or replace function public.upsert_live_set_v2(
  p_client uuid,
  p_date date,
  p_day text,
  p_program text,
  p_exercise text,
  p_set integer,
  p_field text,
  p_value numeric,
  p_at timestamp with time zone,
  p_attempt text default null,
  p_text text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_attempt text := p_attempt;
  saved public.live_set_logs%rowtype;
begin
  perform public.upsert_live_set(
    p_client, p_date, p_day, p_program, p_exercise, p_set, p_field, p_value, p_at, p_attempt, p_text
  );
  if v_attempt is null then
    select r.attempt_id into v_attempt
      from public.live_day_runs r
     where r.client_id = p_client and r.log_date = p_date and r.day_id = p_day
       and r.ended_at is null and r.attempt_id is not null
     order by r.started_at desc
     limit 1;
  end if;
  select * into saved
    from public.live_set_logs
   where client_id = p_client and log_date = p_date and day_id = p_day
     and exercise_name = p_exercise and set_num = p_set
     and attempt_id is not distinct from v_attempt
   limit 1;
  return jsonb_build_object(
    'applied', true,
    'revision', saved.revision,
    'attempt_id', saved.attempt_id,
    'reps', saved.reps,
    'weight', saved.weight,
    'time_text', saved.time_text,
    'distance_text', saved.distance_text,
    'reps_at', saved.reps_at,
    'weight_at', saved.weight_at,
    'time_at', saved.time_at,
    'distance_at', saved.distance_at
  );
end;
$$;

revoke all on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text) from public, anon;
grant execute on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text) to authenticated, service_role;
revoke all on function public.merge_workout_log(jsonb, jsonb) from public, anon;
revoke all on function public.append_workout_log(uuid, jsonb) from public, anon;
grant execute on function public.append_workout_log(uuid, jsonb) to authenticated, service_role;
revoke all on function public.upsert_live_set_v2(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text) from public, anon;
grant execute on function public.upsert_live_set_v2(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text) to authenticated, service_role;
revoke all on function public.start_live_day(uuid, date, text, text, text, uuid, text) from public, anon;
grant execute on function public.start_live_day(uuid, date, text, text, text, uuid, text) to authenticated, service_role;
