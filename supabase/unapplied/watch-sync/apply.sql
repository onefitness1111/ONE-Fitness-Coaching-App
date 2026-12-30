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

-- One row per watch attempt. Ended attempts never reopen.
create table if not exists public.watch_attempts (
  attempt_id text primary key,
  client_id uuid not null,
  log_date date not null,
  day_id text not null,
  program_id text,
  status text not null check (status in ('open', 'finished', 'abandoned')),
  coach_visible boolean not null default false,
  session_coach_id uuid,
  opened_at timestamptz not null default now(),
  finished_at timestamptz,
  expires_at timestamptz not null default (now() + interval '3 hours')
);

alter table public.watch_attempts add column if not exists session_coach_id uuid;

alter table public.watch_attempts enable row level security;
revoke all on public.watch_attempts from anon, authenticated;
grant select on public.watch_attempts to authenticated, service_role;

alter table public.watch_live_sets enable row level security;
alter table public.watch_attempt_runs enable row level security;

-- The coach read policy is created after watch_session_active exists.

revoke all on public.watch_live_sets, public.watch_attempt_runs from anon, authenticated;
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
  -- A null is a clear only when the client says so. A set-level stamp alone
  -- does not turn an untouched empty field into a clear.
  select coalesce(p_set->>'cleared', '') in ('true', 't')
      or coalesce(p_set->'clearedFields', '[]'::jsonb) ? p_field;
$$;

create or replace function public.watch_parse_date(p text)
returns date
language plpgsql
immutable
as $$
begin
  if p is null or btrim(p) = '' then return null; end if;
  return p::date;
exception when others then
  return null;
end;
$$;

-- Same booking the schedule treats as still on: not cancelled, and not an
-- early cancel, late cancel, coach cancel, or no-show. Unmarked and
-- checked-in bookings stay active.
create or replace function public.watch_booking_counts(p_cancelled timestamptz, p_status text)
returns boolean
language sql
immutable
as $$
  select p_cancelled is null
     and (p_status is null or p_status = 'checked-in');
$$;

create or replace function public.watch_lock(p_client uuid)
returns void
language plpgsql
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended(p_client::text, 0));
end;
$$;

create or replace function public.watch_business_timezone()
returns text
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  zone text;
begin
  if to_regclass('public.platform_settings') is null then
    return 'America/Los_Angeles';
  end if;
  execute $q$
    select coalesce(nullif(data->>'businessTimeZone', ''), 'America/Los_Angeles')
      from public.platform_settings
     order by updated_at desc nulls last
     limit 1
  $q$ into zone;
  return coalesce(zone, 'America/Los_Angeles');
exception when others then
  return 'America/Los_Angeles';
end;
$$;

-- Owner decision, kept in this one place: a coach-started live run currently
-- unlocks that client's watch sets for the coach who started it. No booking
-- is required. Leave this true until the owner requires a booking.
create or replace function public.watch_coach_start_unlocks_sets()
returns boolean
language sql
immutable
as $$ select true $$;

-- One source of truth for the coach running this session. Ended bookings and
-- ended session runs are skipped before a coach is chosen. A walk-in coach
-- who started the live run is used when no open booking session remains.
-- Owner is not returned here; owner access is separate.
create or replace function public.watch_session_coach(p_client uuid, p_date date, p_day text)
returns uuid
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  zone text;
  local_now timestamp;
  coach uuid;
  booking_start timestamp;
begin
  zone := public.watch_business_timezone();
  local_now := now() at time zone zone;
  if p_date is distinct from local_now::date then
    return null;
  end if;

  if to_regclass('public.bookings') is not null
     and to_regclass('public.session_runs') is not null then
    execute $q$
      select r.trainer_id
        from public.session_runs r
        join public.bookings b
          on b.trainer_id = r.trainer_id and b.date = r.date and b.slot_min = r.slot_min
       where b.client_id = $1
         and public.watch_booking_counts(b.cancelled_at, b.attendance_status)
         and r.ended_at is null
         and r.date = $2::date
         and r.started_at >= now() - make_interval(mins => coalesce(r.duration_min, 60) + 60)
       order by r.started_at desc
       limit 1
    $q$ into coach using p_client, local_now;
    if coach is not null then
      return coach;
    end if;
  end if;

  if to_regclass('public.bookings') is not null then
    execute $q$
      select b.trainer_id,
             (b.date + make_interval(mins => b.slot_min)) - interval '15 minutes'
        from public.bookings b
       where b.client_id = $1
         and public.watch_booking_counts(b.cancelled_at, b.attendance_status)
         and $2 >= ((b.date + make_interval(mins => b.slot_min)) - interval '15 minutes')
         and $2 < ((b.date + make_interval(mins => b.slot_min + coalesce(b.duration_min, 60))) + interval '15 minutes')
         and (
           to_regclass('public.session_runs') is null
           or not exists (
             select 1 from public.session_runs r
              where r.trainer_id = b.trainer_id and r.date = b.date and r.slot_min = b.slot_min
                and r.ended_at is not null
           )
         )
       order by b.slot_min desc
       limit 1
    $q$ into coach, booking_start using p_client, local_now;
    if coach is not null then
      if exists (
        select 1 from public.live_day_runs
         where client_id = p_client and log_date = p_date and day_id = p_day
           and ended_at is not null and started_role in ('coach', 'owner')
           and coalesce(trainer_id, started_by) = coach
           and (ended_at at time zone zone) >= booking_start
      ) then
        coach := null;
      else
        return coach;
      end if;
    end if;
  end if;

  if public.watch_coach_start_unlocks_sets() then
    select coalesce(trainer_id, started_by) into coach
      from public.live_day_runs
     where client_id = p_client and log_date = p_date and day_id = p_day
       and ended_at is null and started_role in ('coach', 'owner')
       and log_date = local_now::date
       and started_at >= now() - interval '4 hours'
     order by started_at desc
     limit 1;
  end if;
  return coach;
end;
$$;

-- Active when that one resolver finds a coach. Callers that need presence
-- use this internally. It is not granted to authenticated.
create or replace function public.watch_session_active(p_client uuid, p_date date, p_day text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select public.watch_session_coach(p_client, p_date, p_day) is not null;
$$;

create or replace function public.watch_coach_authorized(p_client uuid, p_date date, p_day text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    auth.uid() is not null
    and public.watch_session_coach(p_client, p_date, p_day) is not null
    and public.watch_session_coach(p_client, p_date, p_day) = auth.uid(),
    false
  );
$$;

-- The coach who ran this attempt may finish it for two hours after the client
-- finishes, even if the live session has already ended.
create or replace function public.watch_delayed_session_coach(
  p_client uuid, p_date date, p_day text, p_attempt text
)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(auth.uid() is not null
     and coalesce(p_attempt, '') <> ''
     and (
       exists (
         select 1 from public.watch_attempts a
          where a.attempt_id = p_attempt
            and a.client_id = p_client
            and a.log_date = p_date
            and a.day_id = p_day
            and a.session_coach_id = auth.uid()
            and (
              a.status = 'open'
              or (a.status = 'finished' and a.finished_at >= now() - interval '2 hours')
            )
       )
       or exists (
         select 1
           from public.live_day_runs r
           join public.watch_attempts a
             on a.client_id = r.client_id and a.log_date = r.log_date and a.day_id = r.day_id
          where r.client_id = p_client
            and r.log_date = p_date
            and r.day_id = p_day
            and r.started_role in ('coach', 'owner')
            and coalesce(r.trainer_id, r.started_by) = auth.uid()
            and a.attempt_id = p_attempt
            and a.opened_at <= coalesce(r.ended_at, now())
            and (a.session_coach_id is null or a.session_coach_id = auth.uid())
            and (
              a.status = 'open'
              or (a.status = 'finished' and a.finished_at >= now() - interval '2 hours')
            )
       )
     ),
    false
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
        merged := jsonb_set(
          merged,
          '{clearedFields}',
          (
            select coalesce(jsonb_agg(distinct value), '[]'::jsonb)
              from (
                select jsonb_array_elements_text(coalesce(merged->'clearedFields', '[]'::jsonb)) as value
                union
                select field
              ) fields
          ),
          true
        );
      end if;
      continue;
    end if;

    if not (p_new ? field) or public.watch_field_absent(p_new, field) then
      if public.watch_field_absent(merged, field) and not public.watch_field_absent(p_old, field) then
        merged := jsonb_set(merged, array[field], p_old->field, true);
      end if;
      continue;
    end if;

    -- A stored clear stays cleared until a newer edit of this same field.
    if public.watch_field_cleared(p_old, field)
       and (new_at is null or old_at is null or new_at <= old_at) then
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
      merged := jsonb_set(
        merged,
        '{clearedFields}',
        coalesce((
          select jsonb_agg(value)
            from jsonb_array_elements_text(coalesce(merged->'clearedFields', '[]'::jsonb)) value
           where value <> field
        ), '[]'::jsonb),
        true
      );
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
  -- Per-field clears are already applied above. Do not union the whole list.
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

drop function if exists public.watch_match_attempt(uuid, date, text, boolean);

-- Workout identity is the shared attempt id. A two-hour window can accept a
-- delayed finish of that same id. It never treats a different id as the same workout.
create or replace function public.watch_match_attempt(
  p_client uuid, p_date date, p_day text, p_coach boolean, p_attempt text default null
)
returns text
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  found text;
begin
  if coalesce(p_attempt, '') = '' then
    return null;
  end if;
  select attempt_id into found
    from public.watch_attempts
   where attempt_id = p_attempt
     and client_id = p_client
     and log_date = p_date
     and day_id = p_day
     and (
       status = 'open'
       or (status = 'finished' and finished_at >= now() - interval '2 hours')
     );
  if found is null then
    return null;
  end if;
  -- A finished attempt stays mergeable for two hours only for the client,
  -- the owner, the coach still authorized for that session, or the coach
  -- who ran that session.
  if p_coach
     and not coalesce(public.is_owner(), false)
     and not public.watch_coach_authorized(p_client, p_date, p_day)
     and not public.watch_delayed_session_coach(p_client, p_date, p_day, p_attempt) then
    return null;
  end if;
  return found;
end;
$$;

create or replace function public.watch_publish_attempt(p_attempt text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  rec record;
begin
  update public.watch_attempts
     set coach_visible = true,
         session_coach_id = coalesce(
           session_coach_id,
           public.watch_session_coach(client_id, log_date, day_id)
         )
   where attempt_id = p_attempt and status = 'open';
  for rec in
    select * from public.watch_live_sets
     where attempt_id = p_attempt and ended_at is null
  loop
    if rec.reps is not null then
      perform public.watch_mirror_legacy_set(rec.client_id, rec.log_date, rec.day_id, rec.program_id, rec.exercise_name, rec.set_num, 'reps', rec.reps, coalesce(rec.reps_at, now()));
    end if;
    if rec.weight is not null then
      perform public.watch_mirror_legacy_set(rec.client_id, rec.log_date, rec.day_id, rec.program_id, rec.exercise_name, rec.set_num, 'weight', rec.weight, coalesce(rec.weight_at, now()));
    end if;
  end loop;
end;
$$;

create or replace function public.watch_open_attempt_id(p_client uuid, p_date date, p_day text)
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select attempt_id from public.watch_attempts
   where client_id = p_client and log_date = p_date and day_id = p_day
     and status = 'open' and expires_at > now()
   order by opened_at desc
   limit 1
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

  -- A coach may read or merge a known watch attempt only while authorized
  -- for that session, or during the delayed-finish window for the coach
  -- who ran it. Unrelated coaches cannot probe or overwrite the log.
  if auth.uid() is distinct from p_client
     and not coalesce(public.is_owner(), false)
     and exists (
       select 1 from public.watch_attempts
        where attempt_id = p_entry->>'id' and client_id = p_client
     )
     and not public.watch_coach_authorized(
       p_client,
       public.watch_parse_date(p_entry->>'date'),
       coalesce(p_entry->>'dayId', '')
     )
     and not public.watch_delayed_session_coach(
       p_client,
       public.watch_parse_date(p_entry->>'date'),
       coalesce(p_entry->>'dayId', ''),
       p_entry->>'id'
     ) then
    raise exception 'Not allowed.';
  end if;

  perform public.watch_lock(p_client);
  -- Never rewrite an id that already belongs to a saved log.
  if public.watch_parse_date(p_entry->>'date') is not null
     and coalesce(p_entry->>'dayId', '') <> ''
     and (
       auth.uid() = p_client
       or public.watch_session_active(p_client, public.watch_parse_date(p_entry->>'date'), p_entry->>'dayId')
       or public.watch_match_attempt(
         p_client, public.watch_parse_date(p_entry->>'date'), p_entry->>'dayId', true, p_entry->>'id'
       ) is not null
     ) then
    open_attempt := public.watch_match_attempt(
      p_client,
      public.watch_parse_date(p_entry->>'date'),
      p_entry->>'dayId',
      auth.uid() is distinct from p_client,
      p_entry->>'id'
    );
    if open_attempt is not null
       and p_entry->>'id' is distinct from open_attempt
       and not exists (
         select 1 from public.client_records cr,
              jsonb_array_elements(coalesce(cr.data->'workoutLogs', '[]'::jsonb)) l
          where cr.profile_id = p_client and l->>'id' = p_entry->>'id'
       ) then
      p_entry := jsonb_set(p_entry, '{id}', to_jsonb(open_attempt), true);
      p_entry := jsonb_set(p_entry, '{watchShared}', 'true'::jsonb, true);
    end if;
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

  -- An ended row belongs to the previous workout. Start a fresh row for this attempt.
  update public.live_set_logs
     set reps = null, reps_at = null, weight = null, weight_at = null,
         attempt_id = public.watch_open_attempt_id(p_client, p_date, p_day),
         ended_at = null, updated_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day
     and exercise_name = p_exercise and set_num = p_set
     and ended_at is not null;

  if p_field = 'reps' then
    update public.live_set_logs
       set reps = case when p_value is null then null else p_value::int end,
           reps_at = p_at, reps_by = auth.uid(), updated_at = now(), ended_at = null,
           attempt_id = coalesce(attempt_id, public.watch_open_attempt_id(p_client, p_date, p_day))
     where client_id = p_client and log_date = p_date and day_id = p_day
       and exercise_name = p_exercise and set_num = p_set
       and (p_program is null or program_id is null or program_id = p_program)
       and (reps_at is null or reps_at < p_at);
  else
    update public.live_set_logs
       set weight = p_value, weight_at = p_at, weight_by = auth.uid(), updated_at = now(), ended_at = null,
           attempt_id = coalesce(attempt_id, public.watch_open_attempt_id(p_client, p_date, p_day))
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
         and not public.watch_coach_authorized(p_client, p_date, p_day)) then
    raise exception 'Not allowed.';
  end if;
  if coalesce(p_attempt, '') = '' then
    raise exception 'A watch attempt is required.';
  end if;
  if exists (
    select 1 from public.watch_attempts
     where attempt_id = p_attempt
       and (client_id is distinct from p_client
            or log_date is distinct from p_date
            or day_id is distinct from p_day
            or (program_id is not null and p_program is not null and program_id is distinct from p_program))
  ) then
    raise exception 'Not allowed.';
  end if;
  if p_field not in ('reps', 'weight', 'time', 'distance') then
    raise exception 'unknown field %', p_field;
  end if;

  perform public.watch_lock(p_client);

  -- A late op for a finished attempt stays on that attempt and does not reopen it.
  if exists (select 1 from public.watch_attempts where attempt_id = p_attempt and status <> 'open') then
    insert into public.watch_live_sets (client_id, log_date, day_id, program_id, exercise_name, set_num, attempt_id)
    values (p_client, p_date, p_day, p_program, p_exercise, p_set, p_attempt)
    on conflict (client_id, log_date, day_id, exercise_name, set_num, attempt_id) do nothing;
  else
    insert into public.watch_attempts (attempt_id, client_id, log_date, day_id, program_id, status, coach_visible, session_coach_id)
    values (
      p_attempt, p_client, p_date, p_day, p_program, 'open',
      public.watch_session_active(p_client, p_date, p_day),
      public.watch_session_coach(p_client, p_date, p_day)
    )
    on conflict (attempt_id) do update
      set coach_visible = watch_attempts.coach_visible or excluded.coach_visible,
          session_coach_id = coalesce(watch_attempts.session_coach_id, excluded.session_coach_id),
          expires_at = now() + interval '3 hours'
      where watch_attempts.status = 'open';

    insert into public.watch_attempt_runs (client_id, log_date, day_id, attempt_id, ended_at)
    values (p_client, p_date, p_day, p_attempt, null)
    on conflict (client_id, log_date, day_id)
    do update set attempt_id = excluded.attempt_id, ended_at = null, updated_at = now()
      where watch_attempt_runs.ended_at is not null
         or watch_attempt_runs.attempt_id = excluded.attempt_id;

    if public.watch_session_active(p_client, p_date, p_day) then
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
    end if;
  end if;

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

  if applied and p_field in ('reps', 'weight')
     and public.watch_session_active(p_client, p_date, p_day)
     and exists (select 1 from public.watch_attempts where attempt_id = p_attempt and status = 'open') then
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

-- Coach or owner write path. Internal upsert_watch_live_set stays revoked.
create or replace function public.watch_upsert_coach_set(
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
begin
  if auth.uid() is null
     or (
       not coalesce(public.is_owner(), false)
       and not public.watch_coach_authorized(p_client, p_date, p_day)
     ) then
    raise exception 'Not allowed.';
  end if;
  return public.upsert_watch_live_set(
    p_client, p_date, p_day, p_program, p_exercise, p_set, p_field, p_value, p_at, p_attempt, p_text, p_cleared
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
  perform public.watch_lock(auth.uid());
  saved := public.append_watch_workout_log(auth.uid(), p_entry);
  update public.watch_attempts
     set status = 'finished', finished_at = now(), coach_visible = false
   where attempt_id = coalesce(p_entry->>'id', '')
     and client_id = auth.uid()
     and status = 'open';
  update public.watch_attempt_runs
     set ended_at = now(), updated_at = now()
   where client_id = auth.uid()
     and attempt_id = coalesce(p_entry->>'id', '')
     and ended_at is null;
  update public.watch_live_sets
     set ended_at = now()
   where client_id = auth.uid()
     and attempt_id = coalesce(p_entry->>'id', '')
     and ended_at is null;
  -- Close only the legacy rows this attempt mirrored. Do not end the coach session.
  update public.live_set_logs
     set ended_at = now()
   where client_id = auth.uid()
     and attempt_id = coalesce(p_entry->>'id', '')
     and ended_at is null;
  return saved;
end;
$$;

create or replace function public.watch_open_attempt(p_client uuid, p_date date, p_day text)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  open_attempt text;
begin
  if auth.uid() is null
     or (auth.uid() is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;
  -- The client can always see their own open attempt. A coach sees it only
  -- during an active coaching session.
  if auth.uid() is distinct from p_client
     and not coalesce(public.is_owner(), false)
     and not public.watch_coach_authorized(p_client, p_date, p_day) then
    return null;
  end if;
  open_attempt := public.watch_open_attempt_id(p_client, p_date, p_day);
  -- A booking that opens mid-workout must publish sets logged before the window.
  if open_attempt is not null
     and auth.uid() is distinct from p_client
     and (coalesce(public.is_owner(), false) or public.watch_coach_authorized(p_client, p_date, p_day)) then
    perform public.watch_publish_attempt(open_attempt);
  end if;
  return open_attempt;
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
  perform public.watch_lock(p_client);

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

  perform public.watch_lock(p_client);
  open_attempt := public.watch_open_attempt_id(p_client, p_date, p_day);
  if open_attempt is not null
     and (auth.uid() = p_client
          or coalesce(public.is_owner(), false)
          or public.watch_coach_authorized(p_client, p_date, p_day)) then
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

  -- A known watch attempt cannot be rewritten through the legacy log RPC
  -- by a coach who is not the session coach or the delayed-finish coach.
  if auth.uid() is distinct from p_client
     and not coalesce(public.is_owner(), false)
     and exists (
       select 1 from public.watch_attempts
        where attempt_id = p_entry->>'id' and client_id = p_client
     )
     and not public.watch_coach_authorized(
       p_client,
       public.watch_parse_date(p_entry->>'date'),
       coalesce(p_entry->>'dayId', '')
     )
     and not public.watch_delayed_session_coach(
       p_client,
       public.watch_parse_date(p_entry->>'date'),
       coalesce(p_entry->>'dayId', ''),
       p_entry->>'id'
     ) then
    raise exception 'Not allowed.';
  end if;

  -- Empty or invalid dates stay on the legacy path. Never cast them.
  if public.watch_parse_date(p_entry->>'date') is not null
     and coalesce(p_entry->>'dayId', '') <> ''
     and (
       auth.uid() = p_client
       or public.watch_session_active(
         p_client, public.watch_parse_date(p_entry->>'date'), p_entry->>'dayId'
       )
       or public.watch_match_attempt(
         p_client, public.watch_parse_date(p_entry->>'date'), p_entry->>'dayId', true, p_entry->>'id'
       ) is not null
     ) then
    open_attempt := public.watch_match_attempt(
      p_client,
      public.watch_parse_date(p_entry->>'date'),
      p_entry->>'dayId',
      auth.uid() is distinct from p_client,
      p_entry->>'id'
    );
    if open_attempt is not null then
      perform public.watch_lock(p_client);
      perform public.append_watch_workout_log(p_client, p_entry);
      return;
    end if;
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

create or replace function public.watch_run_tied_to_attempt(p_client uuid, p_date date, p_day text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.watch_attempts
     where client_id = p_client and log_date = p_date
       and (p_day is null or day_id = p_day)
       and status = 'open'
  ) or exists (
    select 1 from public.watch_attempt_runs
     where client_id = p_client and log_date = p_date
       and (p_day is null or day_id = p_day)
       and ended_at is null
  );
$$;

create or replace function public.end_live_logs(p_client uuid, p_date date, p_day text default null::text)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  rec record;
  watch_tied boolean;
  can_end_watch boolean;
begin
  if auth.uid() is null
     or (
       auth.uid() is distinct from p_client
       and not coalesce(public.is_owner(), false)
       and not coalesce(public.coach_works_with_client(p_client), false)
     ) then
    raise exception 'Not allowed.';
  end if;

  -- Ordinary phone-only workouts keep the previous end behavior.
  -- Watch-tied runs evaluate authorization before any row is ended.
  if p_day is null then
    for rec in
      select distinct day_id from public.live_day_runs
       where client_id = p_client and log_date = p_date and ended_at is null
      union
      select distinct day_id from public.watch_attempts
       where client_id = p_client and log_date = p_date and status = 'open'
    loop
      watch_tied := public.watch_run_tied_to_attempt(p_client, p_date, rec.day_id);
      can_end_watch := auth.uid() = p_client
        or coalesce(public.is_owner(), false)
        or public.watch_coach_authorized(p_client, p_date, rec.day_id);
      if watch_tied and not can_end_watch then
        continue;
      end if;
      update public.live_set_logs set ended_at = now()
       where client_id = p_client and log_date = p_date and day_id = rec.day_id and ended_at is null
         and (attempt_id is null or not public.watch_attempt_known(attempt_id)
              or auth.uid() = p_client or coalesce(public.is_owner(), false)
              or can_end_watch);
      update public.live_day_runs set ended_at = now()
       where client_id = p_client and log_date = p_date and day_id = rec.day_id and ended_at is null;
      if can_end_watch then
        update public.watch_live_sets set ended_at = now()
         where client_id = p_client and log_date = p_date and day_id = rec.day_id and ended_at is null;
        update public.watch_attempt_runs set ended_at = now(), updated_at = now()
         where client_id = p_client and log_date = p_date and day_id = rec.day_id and ended_at is null;
        update public.watch_attempts
           set status = 'finished', finished_at = coalesce(finished_at, now()), coach_visible = false
         where client_id = p_client and log_date = p_date and day_id = rec.day_id and status = 'open';
      end if;
    end loop;
    -- Phone-only days with live rows but no open live_day_runs still close.
    update public.live_set_logs set ended_at = now()
     where client_id = p_client and log_date = p_date and ended_at is null
       and (attempt_id is null or not public.watch_attempt_known(attempt_id))
       and not public.watch_run_tied_to_attempt(p_client, p_date, day_id);
    return;
  end if;

  watch_tied := public.watch_run_tied_to_attempt(p_client, p_date, p_day);
  can_end_watch := auth.uid() = p_client
    or coalesce(public.is_owner(), false)
    or public.watch_coach_authorized(p_client, p_date, p_day);
  if watch_tied and not can_end_watch then
    return;
  end if;

  update public.live_set_logs set ended_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null
     and (attempt_id is null or not public.watch_attempt_known(attempt_id)
          or auth.uid() = p_client or coalesce(public.is_owner(), false)
          or can_end_watch);
  update public.live_day_runs set ended_at = now()
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null;
  if can_end_watch then
    update public.watch_live_sets set ended_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null;
    update public.watch_attempt_runs set ended_at = now(), updated_at = now()
     where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null;
    update public.watch_attempts
       set status = 'finished', finished_at = coalesce(finished_at, now()), coach_visible = false
     where client_id = p_client and log_date = p_date and day_id = p_day and status = 'open';
  end if;
end;
$$;

-- Same live start as today, then publish an already-open watch attempt into the session.
create or replace function public.start_live_day(p_client uuid, p_date date, p_day text, p_program text, p_role text, p_trainer uuid)
returns uuid
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  existing uuid;
  new_id uuid;
  marker text;
  open_attempt text;
  rec record;
  derived_role text;
begin
  if auth.uid() is null then
    raise exception 'Not allowed.';
  end if;
  -- Role and trainer come from the signed-in account, not the caller.
  if auth.uid() = p_client then
    derived_role := 'client';
  elsif coalesce(public.is_owner(), false) then
    derived_role := 'owner';
  elsif coalesce(public.current_user_role(), '') = 'coach' then
    derived_role := 'coach';
  else
    raise exception 'Not allowed.';
  end if;
  if auth.uid() is distinct from p_client
     and not coalesce(public.is_owner(), false)
     and not coalesce(public.coach_works_with_client(p_client), false) then
    raise exception 'Not allowed.';
  end if;
  p_role := derived_role;
  p_trainer := case when derived_role = 'client' then null else auth.uid() end;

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
    new_id := existing;
  else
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
  end if;

  open_attempt := public.watch_open_attempt_id(p_client, p_date, p_day);
  if open_attempt is not null
     and (auth.uid() = p_client or coalesce(public.is_owner(), false) or public.watch_coach_authorized(p_client, p_date, p_day))
     and public.watch_session_active(p_client, p_date, p_day) then
    perform public.watch_lock(p_client);
    update public.watch_attempts
       set coach_visible = true,
           session_coach_id = coalesce(session_coach_id, public.watch_session_coach(p_client, p_date, p_day))
     where attempt_id = open_attempt and status = 'open';
    for rec in
      select * from public.watch_live_sets
       where attempt_id = open_attempt and ended_at is null
    loop
      if rec.reps is not null then
        perform public.watch_mirror_legacy_set(p_client, p_date, p_day, rec.program_id, rec.exercise_name, rec.set_num, 'reps', rec.reps, coalesce(rec.reps_at, now()));
      end if;
      if rec.weight is not null then
        perform public.watch_mirror_legacy_set(p_client, p_date, p_day, rec.program_id, rec.exercise_name, rec.set_num, 'weight', rec.weight, coalesce(rec.weight_at, now()));
      end if;
    end loop;
  end if;
  return new_id;
end;
$$;

-- Internal existence check. Not granted to authenticated, so it is not an
-- HTTP oracle. RLS uses the private-schema wrapper below.
create or replace function public.watch_attempt_known(p_attempt text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (select 1 from public.watch_attempts where attempt_id = p_attempt);
$$;
revoke all on function public.watch_attempt_known(text) from public, anon, authenticated;
grant execute on function public.watch_attempt_known(text) to service_role;

create schema if not exists watch_internal;
revoke all on schema watch_internal from public, anon;
grant usage on schema watch_internal to authenticated, service_role;

create or replace function watch_internal.attempt_is_watch(p_attempt text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select public.watch_attempt_known(p_attempt);
$$;
revoke all on function watch_internal.attempt_is_watch(text) from public, anon;
grant execute on function watch_internal.attempt_is_watch(text) to authenticated, service_role;

-- Watch mirrors stay in live_set_logs, but a coach can read them only while
-- the session is active. Phone-only rows have no watch attempt and stay visible.
drop policy if exists live_set_logs_rw on public.live_set_logs;
create policy live_set_logs_rw on public.live_set_logs
  for all using (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or (
      public.coach_works_with_client(client_id)
      and (
        attempt_id is null
        or not watch_internal.attempt_is_watch(attempt_id)
        or public.watch_coach_authorized(client_id, log_date, day_id)
      )
    )
  )
  with check (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or public.coach_works_with_client(client_id)
  );

drop policy if exists watch_attempts_read on public.watch_attempts;
create policy watch_attempts_read on public.watch_attempts
  for select using (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or (
      public.coach_works_with_client(client_id)
      and public.watch_coach_authorized(client_id, log_date, day_id)
    )
  );

drop policy if exists watch_attempt_runs_read on public.watch_attempt_runs;
create policy watch_attempt_runs_read on public.watch_attempt_runs
  for select using (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or (
      public.coach_works_with_client(client_id)
      and public.watch_coach_authorized(client_id, log_date, day_id)
    )
  );

drop policy if exists watch_live_sets_rw on public.watch_live_sets;
create policy watch_live_sets_rw on public.watch_live_sets
  for all using (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or (
      public.coach_works_with_client(client_id)
      and public.watch_coach_authorized(client_id, log_date, day_id)
    )
  )
  with check (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or (
      public.coach_works_with_client(client_id)
      and public.watch_coach_authorized(client_id, log_date, day_id)
    )
  );

revoke all on function public.watch_coach_start_unlocks_sets() from public, anon, authenticated;
revoke all on function public.watch_lock(uuid) from public, anon, authenticated;
grant execute on function public.watch_lock(uuid) to service_role;
revoke all on function public.watch_booking_counts(timestamptz, text) from public, anon;
revoke all on function public.watch_match_attempt(uuid, date, text, boolean, text) from public, anon, authenticated;
revoke all on function public.watch_publish_attempt(text) from public, anon, authenticated;
revoke all on function public.watch_business_timezone() from public, anon, authenticated;
revoke all on function public.watch_booking_counts(timestamptz, text) from public, anon, authenticated;
revoke all on function public.watch_session_coach(uuid, date, text) from public, anon, authenticated;
revoke all on function public.watch_delayed_session_coach(uuid, date, text, text) from public, anon, authenticated;
revoke all on function public.watch_run_tied_to_attempt(uuid, date, text) from public, anon, authenticated;
revoke all on function public.watch_coach_authorized(uuid, date, text) from public, anon;
grant execute on function public.watch_coach_authorized(uuid, date, text) to authenticated, service_role;
revoke all on function public.watch_parse_date(text) from public, anon, authenticated;
revoke all on function public.watch_parse_ts(text) from public, anon, authenticated;
revoke all on function public.watch_field_absent(jsonb, text) from public, anon, authenticated;
revoke all on function public.watch_field_stamp_key(text) from public, anon, authenticated;
revoke all on function public.watch_field_cleared(jsonb, text) from public, anon, authenticated;
revoke all on function public.merge_workout_set(jsonb, jsonb) from public, anon, authenticated;
revoke all on function public.merge_workout_log(jsonb, jsonb) from public, anon, authenticated;
revoke all on function public.watch_open_attempt_id(uuid, date, text) from public, anon, authenticated;
revoke all on function public.watch_mirror_legacy_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) from public, anon, authenticated;
revoke all on function public.upsert_watch_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon, authenticated;
revoke all on function public.watch_session_active(uuid, date, text) from public, anon, authenticated;
grant execute on function public.watch_session_active(uuid, date, text) to service_role;
revoke all on function public.watch_sync_capability() from public, anon;
grant execute on function public.watch_sync_capability() to authenticated, service_role;
revoke all on function public.append_watch_workout_log(uuid, jsonb) from public, anon;
grant execute on function public.append_watch_workout_log(uuid, jsonb) to authenticated, service_role;
revoke all on function public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon;
grant execute on function public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) to authenticated, service_role;
revoke all on function public.watch_upsert_coach_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon;
grant execute on function public.watch_upsert_coach_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) to authenticated, service_role;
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
revoke all on function public.start_live_day(uuid, date, text, text, text, uuid) from public, anon;
grant execute on function public.start_live_day(uuid, date, text, text, text, uuid) to authenticated, service_role;
