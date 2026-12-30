-- Restores the live function bodies and uniqueness from 2026-12-30.
-- STAGED. Do not run against live Supabase unless the owner asks to roll back.

drop function if exists public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamp with time zone, text, text);
drop function if exists public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text);
drop function if exists public.merge_workout_log(jsonb, jsonb);

drop index if exists public.live_set_logs_attempt_uidx;
drop index if exists public.live_set_logs_legacy_uidx;

-- The old unique key cannot hold two attempts. Keep the newest row for each
-- legacy key, then restore that key.
delete from public.live_set_logs a
 using public.live_set_logs b
 where a.client_id = b.client_id
   and a.log_date = b.log_date
   and a.day_id = b.day_id
   and a.exercise_name = b.exercise_name
   and a.set_num = b.set_num
   and a.updated_at < b.updated_at;

alter table public.live_set_logs
  drop constraint if exists live_set_logs_client_id_log_date_day_id_exercise_name_set_n_key;

alter table public.live_set_logs
  add constraint live_set_logs_client_id_log_date_day_id_exercise_name_set_n_key
  unique (client_id, log_date, day_id, exercise_name, set_num);

create or replace function public.upsert_live_set(
  p_client uuid,
  p_date date,
  p_day text,
  p_program text,
  p_exercise text,
  p_set integer,
  p_field text,
  p_value numeric,
  p_at timestamp with time zone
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
$$;

revoke all on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) from public, anon;
grant execute on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) to authenticated, service_role;
