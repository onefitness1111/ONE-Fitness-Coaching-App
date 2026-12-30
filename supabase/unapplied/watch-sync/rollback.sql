-- rollback_v4.sql (Hardened Round 4 — Post-Review Simplified Architecture)
-- Disables Watch synchronization cleanly WITHOUT deleting, exposing, or allowing unauthorized
-- modification of retained Watch records.
-- Clients without a watch keep 100% today's live_day_runs handoff behavior after rollback.
-- Guard triggers on client_records, live_set_logs, and live_day_runs REMAIN ACTIVE after rollback!

begin;

-- 1. Capability probe reports false
create or replace function public.watch_sync_capability()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select false;
$$;
revoke all on function public.watch_sync_capability() from public, anon, authenticated;
grant execute on function public.watch_sync_capability() to authenticated, service_role;

-- 2. Revoke EXECUTE on Watch sync/write RPCs from authenticated
revoke execute on function public.watch_start_attempt(uuid, date, text, text, text, timestamptz) from authenticated;
revoke execute on function public.watch_open_attempt(uuid, date, text) from authenticated;
revoke execute on function public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from authenticated;
revoke execute on function public.watch_upsert_coach_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from authenticated;
revoke execute on function public.watch_end_attempt(text) from authenticated;
revoke execute on function public.append_watch_workout_log(uuid, jsonb) from authenticated;
revoke execute on function public.watch_append_own_log(jsonb) from authenticated;
-- Comment saves stay available after rollback so retained watch logs can still be annotated.
grant execute on function public.watch_set_workout_comment(uuid, text, text, timestamptz) to authenticated, service_role;
revoke execute on function public.watch_close_other_days(uuid, text, date) from authenticated;

-- 3. Remove watch_attempts and watch_live_sets from realtime publication
do $$
begin
  if exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'watch_attempts') then
    alter publication supabase_realtime drop table public.watch_attempts;
  end if;
  if exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'watch_live_sets') then
    alter publication supabase_realtime drop table public.watch_live_sets;
  end if;
end $$;

-- 3b. Close any currently open Watch attempts so live_day_runs are never left takeover-locked after rollback (P2-2)
update public.watch_attempts
   set status = 'ended',
       ended_at = coalesce(ended_at, now()),
       updated_at = now()
 where status = 'open';

update public.watch_live_sets
   set ended_at = coalesce(ended_at, now())
 where ended_at is null;

-- 4. Lock retained Watch tables to client-own + owner-only SELECT (zero coach access after rollback)
drop policy if exists watch_attempts_select on public.watch_attempts;
create policy watch_attempts_select on public.watch_attempts
  for select to authenticated
  using (client_id = (select auth.uid()) or (select public.is_owner()));

drop policy if exists watch_live_sets_select on public.watch_live_sets;
create policy watch_live_sets_select on public.watch_live_sets
  for select to authenticated
  using (client_id = (select auth.uid()) or (select public.is_owner()));

-- 5. Restore 6-arg start_live_day (100% today's no-Watch handoff behavior + anti-impersonation)
drop function if exists public.start_live_day(uuid, date, text, text, text, uuid, text);
create or replace function public.start_live_day(
  p_client uuid, p_date date, p_day text, p_program text, p_role text, p_trainer uuid
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_existing public.live_day_runs%rowtype;
  v_new_id uuid;
  v_trainer uuid := p_trainer;
  v_marker text;
  v_now timestamptz := now();
begin
  if v_uid is null or p_role not in ('client', 'coach', 'owner') then
    raise exception 'Not allowed.';
  end if;
  if v_uid is distinct from p_client
     and not coalesce(public.is_owner(), false)
     and not coalesce(public.coach_works_with_client(p_client), false) then
    raise exception 'Not allowed.';
  end if;
  if p_role = 'client' and v_uid is distinct from p_client and not coalesce(public.is_owner(), false) then
    raise exception 'Not allowed.';
  end if;
  if p_role = 'owner' and not coalesce(public.is_owner(), false) then
    raise exception 'Not allowed.';
  end if;
  if coalesce(public.is_coach(), false) and not coalesce(public.is_owner(), false) and v_uid is distinct from p_client then
    if p_role <> 'coach' or (p_trainer is not null and p_trainer is distinct from v_uid) then
      raise exception 'Not allowed.';
    end if;
    v_trainer := v_uid;
  end if;

  update public.live_day_runs r set ended_at = v_now
   where r.client_id = p_client and r.ended_at is null
     and (r.day_id is distinct from p_day or r.log_date is distinct from p_date)
     and (v_uid = p_client or coalesce(public.is_owner(), false)
          or not watch_internal.live_run_has_open_watch(r.id)
          or (r.started_role = 'coach' and coalesce(r.trainer_id, r.started_by) = v_uid)
          or r.started_role = 'client'
          or r.started_at < v_now - interval '3 hours');

  update public.live_set_logs s set ended_at = v_now
   where s.client_id = p_client and s.ended_at is null
     and s.exercise_name in ('__day_started_coach__', '__day_started_client__')
     and (s.day_id is distinct from p_day or s.log_date is distinct from p_date)
     and not exists (
       select 1 from public.live_day_runs r
        where r.client_id = s.client_id and r.log_date = s.log_date and r.day_id = s.day_id and r.ended_at is null
     );

  select * into v_existing
    from public.live_day_runs
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null
   for update;

  if found then
    if not watch_internal.live_run_has_open_watch(v_existing.id) then
      -- Preserve 100% today's no-Watch handoff behavior
      if p_role in ('coach', 'owner') then
        update public.live_day_runs
           set started_role = p_role,
               trainer_id = coalesce(v_trainer, v_uid),
               started_by = v_uid
         where id = v_existing.id;
      end if;
      return v_existing.id;
    elsif not coalesce(public.is_owner(), false)
          and v_uid is distinct from p_client
          and v_existing.started_role in ('coach', 'owner')
          and coalesce(v_existing.trainer_id, v_existing.started_by) is distinct from v_uid
          and v_existing.started_at >= v_now - interval '3 hours' then
      raise exception 'Another coach is already running this session.';
    elsif v_existing.started_role = 'client' and p_role in ('coach', 'owner')
          or v_existing.started_at < v_now - interval '3 hours'
          or (coalesce(public.is_owner(), false) and p_role in ('coach', 'owner') and coalesce(v_existing.trainer_id, v_existing.started_by) is distinct from v_uid) then
      update public.live_day_runs set ended_at = v_now where id = v_existing.id;
    else
      return v_existing.id;
    end if;
  end if;

  insert into public.live_day_runs (
    client_id, log_date, day_id, program_id, started_by, started_role, trainer_id
  ) values (
    p_client, p_date, p_day, p_program, v_uid, p_role,
    case when p_role = 'client' then null else coalesce(v_trainer, v_uid) end
  ) returning id into v_new_id;

  v_marker := case when p_role = 'client' then '__day_started_client__' else '__day_started_coach__' end;
  insert into public.live_set_logs (
    client_id, log_date, day_id, program_id, exercise_name, set_num, reps, reps_at, reps_by
  ) values (
    p_client, p_date, p_day, p_program, v_marker, 0, 0, v_now, v_uid
  )
  on conflict (client_id, log_date, day_id, exercise_name, set_num)
  do update set ended_at = null, updated_at = v_now, reps_at = v_now, reps_by = v_uid;

  return v_new_id;
end;
$$;
revoke all on function public.start_live_day(uuid, date, text, text, text, uuid) from public, anon, authenticated;
grant execute on function public.start_live_day(uuid, date, text, text, text, uuid) to authenticated, service_role;

-- NOTE: trg_client_records_protect_watch_logs, trg_live_set_logs_protect_watch, and
-- trg_live_day_runs_guard REMAIN ACTIVE after rollback.

commit;
