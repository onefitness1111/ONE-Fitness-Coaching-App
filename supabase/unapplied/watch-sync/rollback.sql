-- Disables watch sync and restores the live legacy functions.
-- In-progress watch rows stay in watch_live_sets and watch_attempt_runs.
-- Legacy live_set_logs and client_records rows are not deleted.

revoke all on function public.watch_open_attempt(uuid, date, text) from public, anon, authenticated;
revoke all on function public.watch_append_own_log(jsonb) from public, anon, authenticated;
revoke all on function public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon, authenticated;
do $$ begin
  revoke all on function public.watch_upsert_coach_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon, authenticated;
exception when undefined_function then null;
end $$;
revoke all on function public.upsert_watch_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon, authenticated;
revoke all on function public.append_watch_workout_log(uuid, jsonb) from public, anon, authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and exists (
       select 1 from pg_publication_tables
        where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'watch_live_sets'
     ) then
    alter publication supabase_realtime drop table public.watch_live_sets;
  end if;
end $$;

create or replace function public.watch_sync_capability()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$ select false $$;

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
$function$;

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
$function$;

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
     where client_id = p_client and log_date = p_date and ended_at is null
       and (attempt_id is null or not public.watch_attempt_known(attempt_id)
            or auth.uid() = p_client or coalesce(public.is_owner(), false));
    update public.live_day_runs set ended_at = now()
     where client_id = p_client and log_date = p_date and ended_at is null;
    return;
  end if;
  update public.live_set_logs set ended_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null
     and (attempt_id is null or not public.watch_attempt_known(attempt_id)
          or auth.uid() = p_client or coalesce(public.is_owner(), false));
  update public.live_day_runs set ended_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null;
end;
$function$;

revoke all on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) from public, anon;
grant execute on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) to authenticated, service_role;
revoke all on function public.append_workout_log(uuid, jsonb) from public, anon;
grant execute on function public.append_workout_log(uuid, jsonb) to authenticated, service_role;
revoke all on function public.end_live_logs(uuid, date, text) from public, anon;
grant execute on function public.end_live_logs(uuid, date, text) to authenticated, service_role;

-- Keep watch mirrors hidden from coaches after rollback. Phone-only rows stay readable.
drop policy if exists live_set_logs_rw on public.live_set_logs;
create policy live_set_logs_rw on public.live_set_logs
  for all using (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or (
      coach_works_with_client(client_id)
      and (
        attempt_id is null
        or not watch_internal.attempt_is_watch(attempt_id)
      )
    )
  )
  with check ((client_id = (select auth.uid())) or (select is_owner()) or coach_works_with_client(client_id));

-- After rollback, watch tables are readable only by the client or owner.
drop policy if exists watch_attempts_read on public.watch_attempts;
create policy watch_attempts_read on public.watch_attempts
  for select using (
    client_id = (select auth.uid())
    or (select public.is_owner())
  );

drop policy if exists watch_attempt_runs_read on public.watch_attempt_runs;
create policy watch_attempt_runs_read on public.watch_attempt_runs
  for select using (
    client_id = (select auth.uid())
    or (select public.is_owner())
  );

drop policy if exists watch_live_sets_rw on public.watch_live_sets;
create policy watch_live_sets_rw on public.watch_live_sets
  for select using (
    client_id = (select auth.uid())
    or (select public.is_owner())
  );

revoke all on function public.watch_publish_attempt(text) from public, anon, authenticated;
revoke all on function public.watch_mirror_legacy_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) from public, anon, authenticated;
revoke all on function public.watch_open_attempt_id(uuid, date, text) from public, anon, authenticated;
revoke all on function public.watch_match_attempt(uuid, date, text, boolean, text) from public, anon, authenticated;
revoke all on function public.watch_lock(uuid) from public, anon, authenticated;
revoke all on function public.watch_session_active(uuid, date, text) from public, anon, authenticated;
revoke all on function public.watch_coach_authorized(uuid, date, text) from public, anon, authenticated;
revoke all on function public.watch_attempt_known(text) from public, anon, authenticated;
do $$ begin
  revoke all on function public.watch_delayed_session_coach(uuid, date, text, text) from public, anon, authenticated;
exception when undefined_function then null;
end $$;
do $$ begin
  revoke all on function public.watch_run_tied_to_attempt(uuid, date, text) from public, anon, authenticated;
exception when undefined_function then null;
end $$;
revoke all on function public.watch_sync_capability() from public, anon;
grant execute on function public.watch_sync_capability() to authenticated, service_role;

-- Restore the live start_live_day body. Watch tables stay in place.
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
$function$;
revoke all on function public.start_live_day(uuid, date, text, text, text, uuid) from public, anon;
grant execute on function public.start_live_day(uuid, date, text, text, text, uuid) to authenticated, service_role;
