-- STAGED. Do not apply to live Supabase until the owner approves.
-- Backward compatible: existing upsert_live_set and append_workout_log
-- argument lists keep working. New arguments are optional.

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

  if p_attempt is null then
    insert into public.live_set_logs (client_id, log_date, day_id, program_id, exercise_name, set_num)
    values (p_client, p_date, p_day, p_program, p_exercise, p_set)
    on conflict (client_id, log_date, day_id, exercise_name, set_num) where attempt_id is null
    do nothing;
  else
    insert into public.live_set_logs (client_id, log_date, day_id, program_id, exercise_name, set_num, attempt_id)
    values (p_client, p_date, p_day, p_program, p_exercise, p_set, p_attempt)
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
       and attempt_id is not distinct from p_attempt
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
       and attempt_id is not distinct from p_attempt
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
       and attempt_id is not distinct from p_attempt
       and (time_at is null or time_at < p_at);
  else
    update public.live_set_logs
       set distance_text = p_text,
           distance_at = p_at,
           revision = revision + 1,
           updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and attempt_id is not distinct from p_attempt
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
      existing := logs->i;
      logs := jsonb_set(logs, array[i::text], public.merge_workout_log(existing, p_entry));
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
begin
  if p_old is null then
    return p_new;
  end if;
  -- A log with no per-set timestamps keeps the previous replace behavior.
  if p_new->'exercises' is null or jsonb_typeof(p_new->'exercises') <> 'array' then
    return p_new;
  end if;
  if not exists (
    select 1
    from jsonb_array_elements(coalesce(p_new->'exercises', '[]'::jsonb)) ex,
         jsonb_array_elements(coalesce(ex->'sets', '[]'::jsonb)) s
    where s ? 'setLoggedAt'
  ) then
    return p_new;
  end if;

  for i in 0 .. jsonb_array_length(p_new->'exercises') - 1 loop
    new_ex := p_new->'exercises'->i;
    old_ex := null;
    for j in 0 .. jsonb_array_length(coalesce(p_old->'exercises', '[]'::jsonb)) - 1 loop
      if (p_old->'exercises'->j->>'exerciseId' is not null
          and p_old->'exercises'->j->>'exerciseId' = new_ex->>'exerciseId')
         or (p_old->'exercises'->j->>'name' = new_ex->>'name') then
        old_ex := p_old->'exercises'->j;
        exit;
      end if;
    end loop;
    out_sets := '[]'::jsonb;
    if old_ex is null then
      out_ex := out_ex || jsonb_build_array(new_ex);
      continue;
    end if;
    for j in 0 .. jsonb_array_length(coalesce(new_ex->'sets', '[]'::jsonb)) - 1 loop
      new_set := new_ex->'sets'->j;
      old_set := null;
      matched := false;
      for i in 0 .. jsonb_array_length(coalesce(old_ex->'sets', '[]'::jsonb)) - 1 loop
        if (old_ex->'sets'->i->>'setNum') = (new_set->>'setNum') then
          old_set := old_ex->'sets'->i;
          matched := true;
          exit;
        end if;
      end loop;
      if matched
         and coalesce(old_set->>'setLoggedAt', '') > coalesce(new_set->>'setLoggedAt', '') then
        out_sets := out_sets || jsonb_build_array(old_set);
      else
        out_sets := out_sets || jsonb_build_array(new_set);
      end if;
    end loop;
    -- Keep an older set the newer payload omitted only when that set was
  -- written after this save started. A coach deletion omits the set and
  -- stamps a newer loggedAt, so the omitted set stays deleted.
    for j in 0 .. jsonb_array_length(coalesce(old_ex->'sets', '[]'::jsonb)) - 1 loop
      old_set := old_ex->'sets'->j;
      matched := false;
      for i in 0 .. jsonb_array_length(out_sets) - 1 loop
        if (out_sets->i->>'setNum') = (old_set->>'setNum') then
          matched := true;
          exit;
        end if;
      end loop;
      if not matched
         and coalesce(old_set->>'setLoggedAt', '') > coalesce(p_new->>'loggedAt', '') then
        out_sets := out_sets || jsonb_build_array(old_set);
      end if;
    end loop;
    out_ex := out_ex || jsonb_build_array(jsonb_set(new_ex, '{sets}', out_sets));
  end loop;
  return jsonb_set(merged, '{exercises}', out_ex);
end;
$$;

-- start_live_day used the old unique constraint name. After that constraint
-- is dropped, the marker insert must target the legacy partial index.
create or replace function public.start_live_day(
  p_client uuid, p_date date, p_day text, p_program text, p_role text, p_trainer uuid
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
  on conflict (client_id, log_date, day_id, exercise_name, set_num) where attempt_id is null
  do update set ended_at = null, updated_at = now(), reps_at = now(), reps_by = auth.uid();

  return new_id;
end;
$$;

revoke all on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text) from public, anon;
grant execute on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text) to authenticated, service_role;
revoke all on function public.merge_workout_log(jsonb, jsonb) from public, anon;
revoke all on function public.append_workout_log(uuid, jsonb) from public, anon;
grant execute on function public.append_workout_log(uuid, jsonb) to authenticated, service_role;
