-- apply_v4.sql (Hardened Round 4 — Post-Review Simplified Architecture)
-- ONE Fitness | Apple Watch V1
-- Isolated Attempt-Bound Watch Store + Single Binding Function + Single Authorization Function
-- + Unforgeable Tx Grants + Rollback-Persistent Silent-Preservation Guard Triggers.

begin;

-- =============================================================================
-- 1. NON-EXPOSED INTERNAL SCHEMA & UNFORGEABLE TX GRANT TABLE
-- =============================================================================
create schema if not exists watch_internal;
revoke all on schema watch_internal from public, anon, authenticated;
grant usage on schema watch_internal to service_role;

-- Unforgeable per-transaction authorization marker for append_watch_workout_log / coachComment.
-- RLS enabled with zero policies + zero privileges for authenticated/anon.
create table if not exists watch_internal.tx_explicit_end (
  txid text primary key
);
alter table watch_internal.tx_explicit_end enable row level security;
revoke all on watch_internal.tx_explicit_end from public, anon, authenticated;

create or replace function watch_internal.mark_explicit_end()
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  insert into watch_internal.tx_explicit_end (txid) values (pg_current_xact_id()::text)
  on conflict do nothing;
end;
$$;
revoke all on function watch_internal.mark_explicit_end() from public, anon, authenticated;

create or replace function watch_internal.explicit_end_active()
returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from watch_internal.tx_explicit_end where txid = pg_current_xact_id()::text);
$$;
revoke all on function watch_internal.explicit_end_active() from public, anon, authenticated;

create or replace function watch_internal.clear_explicit_end()
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  delete from watch_internal.tx_explicit_end where txid = pg_current_xact_id()::text;
end;
$$;
revoke all on function watch_internal.clear_explicit_end() from public, anon, authenticated;

create table if not exists watch_internal.tx_log_grants (
  txid text not null,
  client_id uuid not null,
  attempt_id text not null,
  primary key (txid, client_id, attempt_id)
);
alter table watch_internal.tx_log_grants enable row level security;
revoke all on watch_internal.tx_log_grants from public, anon, authenticated;
grant all on watch_internal.tx_log_grants to service_role;

-- =============================================================================
-- 2. ISOLATED ATTEMPT-BOUND TABLES (ZERO MIRRORING INTO live_set_logs)
-- =============================================================================
create table if not exists public.watch_attempts (
  attempt_id text primary key,
  client_id uuid not null references public.profiles(id) on delete cascade,
  log_date date not null,
  day_id text not null,
  program_id text,
  status text not null default 'open',
  session_coach_id uuid references public.profiles(id) on delete set null,
  binding_source text check (binding_source in ('booking', 'coach_start')),
  booking_id uuid references public.bookings(id) on delete set null,
  live_run_id uuid references public.live_day_runs(id) on delete set null,
  bound_at timestamptz,
  started_by uuid references public.profiles(id) on delete set null,
  started_at timestamptz not null default now(),
  last_activity_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '3 hours'),
  finished_at timestamptz,
  ended_at timestamptz,
  updated_at timestamptz not null default now()
);

-- Ensure status check supports 'backfill' (idempotent on reapply over existing table)
alter table public.watch_attempts drop constraint if exists watch_attempts_status_check;
alter table public.watch_attempts add constraint watch_attempts_status_check
  check (status in ('open', 'backfill', 'finished', 'ended'));

-- Strict binding consistency CHECK (cascade-safe via watch_attempts_cascade_unbind trigger below)
alter table public.watch_attempts drop constraint if exists watch_attempts_binding_consistent;
alter table public.watch_attempts add constraint watch_attempts_binding_consistent check (
  (session_coach_id is null and binding_source is null and booking_id is null)
  or (session_coach_id is not null and binding_source = 'booking' and booking_id is not null)
  or (session_coach_id is not null and binding_source = 'coach_start' and live_run_id is not null)
);

-- Cascade-safe BEFORE UPDATE trigger: if an ON DELETE SET NULL FK cascade clears
-- session_coach_id, booking_id, or live_run_id (e.g. coach account deletion, booking deletion,
-- or live_day_runs deletion), cleanly unbind the row so watch_attempts_binding_consistent
-- never breaks account deletion cascades, while buggy RPC writes still fail the CHECK!
create or replace function watch_internal.watch_attempts_cascade_unbind()
returns trigger
language plpgsql
as $$
begin
  if (OLD.session_coach_id is not null and NEW.session_coach_id is null)
     or (OLD.binding_source = 'booking' and OLD.booking_id is not null and NEW.booking_id is null)
     or (OLD.binding_source = 'coach_start' and OLD.live_run_id is not null and NEW.live_run_id is null) then
    NEW.session_coach_id := null;
    NEW.binding_source := null;
    NEW.booking_id := null;
    NEW.live_run_id := null;
    NEW.bound_at := null;
  end if;
  return NEW;
end;
$$;

drop trigger if exists trg_watch_attempts_cascade_unbind on public.watch_attempts;
create trigger trg_watch_attempts_cascade_unbind
  before update on public.watch_attempts
  for each row execute function watch_internal.watch_attempts_cascade_unbind();

-- Server-held single current open attempt per client AND program day (Pecs Item 4).
-- Different program days keep independent open attempts, so starting/browsing another day
-- never ends a live workout on the first day.
drop index if exists public.watch_attempts_one_open_per_client_idx;
create unique index if not exists watch_attempts_one_open_per_client_day_idx
  on public.watch_attempts (client_id, log_date, day_id) where (status = 'open');
create index if not exists watch_attempts_client_day_status_idx
  on public.watch_attempts (client_id, log_date, day_id, status, last_activity_at desc);
create index if not exists watch_attempts_coach_open_idx
  on public.watch_attempts (session_coach_id, status) where (status = 'open');
create index if not exists watch_attempts_live_run_open_idx
  on public.watch_attempts (live_run_id) where (status = 'open' and live_run_id is not null);

-- Server-side alias table for offline-minted device IDs that converge onto an active live attempt (P0-1)
create table if not exists public.watch_attempt_aliases (
  alias_attempt_id text primary key,
  canonical_attempt_id text not null references public.watch_attempts(attempt_id) on delete cascade,
  client_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index if not exists watch_attempt_aliases_canonical_idx
  on public.watch_attempt_aliases (canonical_attempt_id);
alter table public.watch_attempt_aliases enable row level security;
revoke all on public.watch_attempt_aliases from public, anon, authenticated;
grant select on public.watch_attempt_aliases to authenticated;
grant all on public.watch_attempt_aliases to service_role;

drop policy if exists watch_attempt_aliases_select on public.watch_attempt_aliases;
create policy watch_attempt_aliases_select on public.watch_attempt_aliases
  for select to authenticated
  using (client_id = (select auth.uid()) or (select public.is_owner()));


create table if not exists public.watch_live_sets (
  id uuid primary key default gen_random_uuid(),
  attempt_id text not null references public.watch_attempts(attempt_id) on delete cascade,
  client_id uuid not null references public.profiles(id) on delete cascade,
  log_date date not null,
  day_id text not null,
  program_id text,
  exercise_name text not null,
  set_num integer not null check (set_num >= 1),
  -- Bilateral fields
  reps integer,
  reps_at timestamptz,
  reps_by uuid,
  reps_cleared boolean not null default false,
  weight numeric,
  weight_at timestamptz,
  weight_by uuid,
  weight_cleared boolean not null default false,
  time_text text,
  time_at timestamptz,
  time_by uuid,
  time_cleared boolean not null default false,
  distance_text text,
  distance_at timestamptz,
  distance_by uuid,
  distance_cleared boolean not null default false,
  -- Unilateral fields (full parity with Swift/Dart LoggedSet & watch_merge_vectors.json)
  first_side_reps integer,
  first_side_reps_at timestamptz,
  first_side_reps_by uuid,
  first_side_reps_cleared boolean not null default false,
  other_side_reps integer,
  other_side_reps_at timestamptz,
  other_side_reps_by uuid,
  other_side_reps_cleared boolean not null default false,
  first_side_weight numeric,
  first_side_weight_at timestamptz,
  first_side_weight_by uuid,
  first_side_weight_cleared boolean not null default false,
  other_side_weight numeric,
  other_side_weight_at timestamptz,
  other_side_weight_by uuid,
  other_side_weight_cleared boolean not null default false,
  first_side_time text,
  first_side_time_at timestamptz,
  first_side_time_by uuid,
  first_side_time_cleared boolean not null default false,
  other_side_time text,
  other_side_time_at timestamptz,
  other_side_time_by uuid,
  other_side_time_cleared boolean not null default false,
  -- Completion / Undo state
  completed boolean not null default false,
  completed_at timestamptz,
  completed_by uuid,
  revision bigint not null default 1,
  updated_at timestamptz not null default now(),
  ended_at timestamptz,
  constraint watch_live_sets_attempt_ex_set_uniq unique (attempt_id, exercise_name, set_num)
);

create index if not exists watch_live_sets_attempt_idx on public.watch_live_sets (attempt_id);
create index if not exists watch_live_sets_client_day_idx on public.watch_live_sets (client_id, log_date, day_id);

-- Strict table grants: SELECT ONLY for authenticated; ZERO for anon/PUBLIC!
alter table public.watch_attempts enable row level security;
alter table public.watch_live_sets enable row level security;
revoke all on public.watch_attempts, public.watch_live_sets from public, anon, authenticated;
grant select on public.watch_attempts, public.watch_live_sets to authenticated;
grant all on public.watch_attempts, public.watch_live_sets to service_role;

-- Add BOTH watch_attempts (cheap mid-session coach discovery) and watch_live_sets to supabase_realtime
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (
      select 1 from pg_publication_tables
       where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'watch_attempts'
    ) then
      alter publication supabase_realtime add table public.watch_attempts;
    end if;
    if not exists (
      select 1 from pg_publication_tables
       where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'watch_live_sets'
    ) then
      alter publication supabase_realtime add table public.watch_live_sets;
    end if;
  end if;
end $$;

-- =============================================================================
-- 3. CAPABILITY PROBE
-- =============================================================================
create or replace function public.watch_sync_capability()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select auth.uid() is not null;
$$;
revoke all on function public.watch_sync_capability() from public, anon, authenticated;
grant execute on function public.watch_sync_capability() to authenticated, service_role;

-- =============================================================================
-- 4. PURE HELPERS & MERGE ENGINE (IDENTICAL TO watch_merge_vectors.json)
-- =============================================================================
create or replace function watch_internal.is_trusted_system()
returns boolean
language sql
stable
set search_path = public, pg_temp
as $$
  select coalesce(auth.role(), '') = 'service_role'
      or (
        auth.uid() is null
        and coalesce(nullif(current_setting('request.jwt.claim.role', true), ''), '') = ''
        and session_user in ('postgres', 'supabase_admin')
      );
$$;

create or replace function watch_internal.safe_numeric(p text)
returns numeric
language plpgsql
immutable
as $$
begin
  if p is null or btrim(p) = '' then return null; end if;
  return btrim(p)::numeric;
exception when others then
  return null;
end;
$$;

create or replace function watch_internal.safe_int(p text)
returns integer
language plpgsql
immutable
as $$
begin
  if p is null or btrim(p) = '' then return null; end if;
  return btrim(p)::integer;
exception when others then
  return null;
end;
$$;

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
    or btrim(coalesce(p_set->>p_field, '')) = '';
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
    else null
  end;
$$;

create or replace function public.watch_field_cleared(p_set jsonb, p_field text)
returns boolean
language sql
immutable
as $$
  select p_set is not null
    and jsonb_typeof(p_set->'clearedFields') = 'array'
    and exists (
      select 1 from jsonb_array_elements_text(p_set->'clearedFields') v where v = p_field
    );
$$;

create or replace function public.watch_parse_date(p text)
returns date
language plpgsql
immutable
as $$
declare
  clean text;
begin
  if p is null then return null; end if;
  clean := btrim(p);
  if clean ~ '^\d{4}-\d{2}-\d{2}$' then return clean::date; end if;
  if clean ~ '^\d{4}-\d{2}-\d{2}T' then return substring(clean from 1 for 10)::date; end if;
  return null;
exception when others then
  return null;
end;
$$;

create or replace function public.watch_booking_counts(p_cancelled timestamptz, p_status text)
returns boolean
language sql
immutable
as $$
  select p_cancelled is null
    and coalesce(lower(btrim(p_status)), '') not in (
      'no-show', 'no_show', 'early-cancel', 'early_cancel', 'late-cancel', 'late_cancel', 'cancelled', 'canceled'
    );
$$;

create or replace function public.merge_workout_set(p_old jsonb, p_new jsonb)
returns jsonb
language plpgsql
immutable
as $$
declare
  merged jsonb := coalesce(p_new, '{}'::jsonb);
  f text;
  stamp_key text;
  old_ts timestamptz;
  new_ts timestamptz;
  old_has boolean;
  new_has boolean;
  old_cleared boolean;
  new_cleared boolean;
  winner text;
  cleared_out jsonb := '[]'::jsonb;
  old_done boolean;
  new_done boolean;
  old_logged timestamptz;
  new_logged timestamptz;
begin
  if p_old is null then return p_new; end if;
  if p_new is null then return p_old; end if;

  foreach f in array array[
    'completedReps', 'completedWeight', 'completedTime', 'completedDistance',
    'firstSideReps', 'otherSideReps', 'firstSideWeight', 'otherSideWeight',
    'firstSideTime', 'otherSideTime'
  ] loop
    stamp_key := public.watch_field_stamp_key(f);
    old_has := not public.watch_field_absent(p_old, f);
    new_has := not public.watch_field_absent(p_new, f);
    old_cleared := public.watch_field_cleared(p_old, f);
    new_cleared := public.watch_field_cleared(p_new, f);
    old_ts := public.watch_parse_ts(p_old->>stamp_key);
    new_ts := public.watch_parse_ts(p_new->>stamp_key);

    if not old_has and not old_cleared and not new_has and not new_cleared then
      continue;
    end if;

    if old_ts is not null and new_ts is not null then
      if new_ts > old_ts then
        winner := 'new';
      elsif old_ts > new_ts then
        winner := 'old';
      else
        if new_cleared and not old_cleared then winner := 'new';
        elsif old_cleared and not new_cleared then winner := 'old';
        else winner := 'new';
        end if;
      end if;
    elsif new_ts is not null then
      if new_has or new_cleared then winner := 'new'; else winner := 'old'; end if;
    elsif old_ts is not null then
      if old_has or old_cleared then winner := 'old'; else winner := 'new'; end if;
    else
      if new_has then winner := 'new';
      elsif old_has then winner := 'old';
      elsif new_cleared then winner := 'new';
      elsif old_cleared then winner := 'old';
      else winner := 'new';
      end if;
    end if;

    if winner = 'new' then
      if new_cleared then
        merged := merged - f;
        cleared_out := cleared_out || to_jsonb(f);
      elsif new_has then
        merged := jsonb_set(merged, array[f], p_new->f, true);
      else
        merged := merged - f;
      end if;
      if new_ts is not null then
        merged := jsonb_set(merged, array[stamp_key], to_jsonb(p_new->>stamp_key), true);
      elsif p_old ? stamp_key and not new_cleared and not new_has then
        merged := jsonb_set(merged, array[stamp_key], p_old->stamp_key, true);
      end if;
    else
      if old_cleared then
        merged := merged - f;
        cleared_out := cleared_out || to_jsonb(f);
      elsif old_has then
        merged := jsonb_set(merged, array[f], p_old->f, true);
      else
        merged := merged - f;
      end if;
      if old_ts is not null then
        merged := jsonb_set(merged, array[stamp_key], to_jsonb(p_old->>stamp_key), true);
      end if;
    end if;
  end loop;

  if jsonb_array_length(cleared_out) > 0 then
    merged := jsonb_set(merged, '{clearedFields}', cleared_out, true);
  else
    merged := merged - 'clearedFields';
  end if;

  old_done := coalesce((p_old->>'completed')::boolean, false);
  new_done := coalesce((p_new->>'completed')::boolean, false);
  old_logged := public.watch_parse_ts(p_old->>'setLoggedAt');
  new_logged := public.watch_parse_ts(p_new->>'setLoggedAt');
  if old_logged is not null and (new_logged is null or old_logged > new_logged) then
    merged := jsonb_set(merged, '{completed}', to_jsonb(old_done), true);
    merged := jsonb_set(merged, '{setLoggedAt}', to_jsonb(p_old->>'setLoggedAt'), true);
  else
    merged := jsonb_set(merged, '{completed}', to_jsonb(new_done), true);
    if new_logged is not null then
      merged := jsonb_set(merged, '{setLoggedAt}', to_jsonb(p_new->>'setLoggedAt'), true);
    elsif old_logged is not null and new_done then
      merged := jsonb_set(merged, '{setLoggedAt}', to_jsonb(p_old->>'setLoggedAt'), true);
    end if;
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
  merged jsonb := coalesce(p_old, '{}'::jsonb) || coalesce(p_new, '{}'::jsonb);
  old_exercises jsonb;
  new_exercises jsonb;
  old_sets jsonb;
  new_sets jsonb;
  old_ex jsonb;
  new_ex jsonb;
  out_ex jsonb := '[]'::jsonb;
  old_set jsonb;
  new_set jsonb;
  out_sets jsonb;
  i int;
  j int;
  k int;
  used boolean[];
  old_rounds int;
  new_rounds int;
  old_comment_ts timestamptz;
  new_comment_ts timestamptz;
begin
  if p_old is null then return p_new; end if;
  if p_new is null then return p_old; end if;

  -- Preserve coachComment / coachCommentAt (newer timestamp wins; keep existing if new omits it)
  old_comment_ts := public.watch_parse_ts(p_old->>'coachCommentAt');
  new_comment_ts := public.watch_parse_ts(p_new->>'coachCommentAt');
  if (p_new->>'coachComment' is null or btrim(p_new->>'coachComment') = '')
     and (p_old->>'coachComment' is not null and btrim(p_old->>'coachComment') <> '')
     and (new_comment_ts is null or (old_comment_ts is not null and old_comment_ts >= new_comment_ts)) then
    merged := jsonb_set(merged, '{coachComment}', p_old->'coachComment', true);
    if p_old ? 'coachCommentAt' then
      merged := jsonb_set(merged, '{coachCommentAt}', p_old->'coachCommentAt', true);
    end if;
  elsif old_comment_ts is not null and new_comment_ts is not null and old_comment_ts > new_comment_ts then
    merged := jsonb_set(merged, '{coachComment}', coalesce(p_old->'coachComment', 'null'::jsonb), true);
    merged := jsonb_set(merged, '{coachCommentAt}', p_old->'coachCommentAt', true);
  end if;

  if jsonb_typeof(p_new->'exercises') <> 'array' then
    if jsonb_typeof(p_old->'exercises') = 'array' then
      return jsonb_set(merged, '{exercises}', p_old->'exercises', true) - 'watchShared';
    end if;
    return merged - 'watchShared';
  end if;

  old_exercises := case when jsonb_typeof(p_old->'exercises') = 'array' then p_old->'exercises' else '[]'::jsonb end;
  new_exercises := p_new->'exercises';

  used := array_fill(false, array[greatest(jsonb_array_length(old_exercises), 1)]);
  for i in 0 .. jsonb_array_length(new_exercises) - 1 loop
    new_ex := new_exercises->i;
    old_ex := null;
    if i < jsonb_array_length(old_exercises)
       and not used[i + 1]
       and old_exercises->i->>'name' = new_ex->>'name' then
      old_ex := old_exercises->i;
      used[i + 1] := true;
    else
      for j in 0 .. jsonb_array_length(old_exercises) - 1 loop
        if not used[j + 1]
           and ((new_ex->>'exerciseId' is not null and old_exercises->j->>'exerciseId' = new_ex->>'exerciseId')
                or old_exercises->j->>'name' = new_ex->>'name') then
          old_ex := old_exercises->j;
          used[j + 1] := true;
          exit;
        end if;
      end loop;
    end if;
    if old_ex is null then
      out_ex := out_ex || jsonb_build_array(new_ex);
      continue;
    end if;

    old_sets := case when jsonb_typeof(old_ex->'sets') = 'array' then old_ex->'sets' else '[]'::jsonb end;
    new_sets := case when jsonb_typeof(new_ex->'sets') = 'array' then new_ex->'sets' else '[]'::jsonb end;
    out_sets := '[]'::jsonb;

    for j in 0 .. jsonb_array_length(new_sets) - 1 loop
      new_set := new_sets->j;
      old_set := null;
      for k in 0 .. jsonb_array_length(old_sets) - 1 loop
        if (old_sets->k->>'setNum') = (new_set->>'setNum') then
          old_set := old_sets->k;
          exit;
        end if;
      end loop;
      out_sets := out_sets || jsonb_build_array(public.merge_workout_set(old_set, new_set));
    end loop;

    for j in 0 .. jsonb_array_length(old_sets) - 1 loop
      old_set := old_sets->j;
      if not exists (
        select 1 from jsonb_array_elements(out_sets) s where s->>'setNum' = old_set->>'setNum'
      ) then
        out_sets := out_sets || jsonb_build_array(old_set);
      end if;
    end loop;

    old_rounds := watch_internal.safe_int(old_ex->>'roundsCompleted');
    new_rounds := watch_internal.safe_int(new_ex->>'roundsCompleted');
    new_ex := jsonb_set(new_ex, '{sets}', out_sets, true);
    if coalesce(p_new->>'watchShared', '') in ('true', 't')
       and (old_rounds is not null or new_rounds is not null) then
      new_ex := jsonb_set(new_ex, '{roundsCompleted}', to_jsonb(greatest(coalesce(old_rounds, 0), coalesce(new_rounds, 0))), true);
    end if;
    out_ex := out_ex || jsonb_build_array(new_ex);
  end loop;

  for j in 0 .. jsonb_array_length(old_exercises) - 1 loop
    if not used[j + 1] then
      out_ex := out_ex || jsonb_build_array(old_exercises->j);
    end if;
  end loop;

  return jsonb_set(merged, '{exercises}', out_ex, true) - 'watchShared';
end;
$$;

revoke all on function public.watch_parse_ts(text) from public, anon, authenticated;
revoke all on function public.watch_field_absent(jsonb, text) from public, anon, authenticated;
revoke all on function public.watch_field_stamp_key(text) from public, anon, authenticated;
revoke all on function public.watch_field_cleared(jsonb, text) from public, anon, authenticated;
revoke all on function public.watch_parse_date(text) from public, anon, authenticated;
revoke all on function public.watch_booking_counts(timestamptz, text) from public, anon, authenticated;
revoke all on function public.merge_workout_set(jsonb, jsonb) from public, anon, authenticated;
revoke all on function public.merge_workout_log(jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.merge_workout_set(jsonb, jsonb) to service_role;
grant execute on function public.merge_workout_log(jsonb, jsonb) to service_role;

-- =============================================================================
-- 5. SIMPLIFIED AUTHORIZATION ENGINE: ONE BINDING FUNCTION, ONE AUTHORIZER
-- =============================================================================
create or replace function watch_internal.business_timezone()
returns text
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  tz text;
begin
  select nullif(btrim(data->>'timezone'), '') into tz
    from public.platform_settings
   where id = 'global'
   limit 1;
  if tz is not null and exists (select 1 from pg_timezone_names where name = tz) then
    return tz;
  end if;
  return 'America/Los_Angeles';
end;
$$;

-- Clean up old multi-function auth helpers if reapplying over an older schema
drop function if exists watch_internal.booking_is_active_for_coach(uuid, uuid, uuid);
drop function if exists watch_internal.find_active_booking_for_new_attempt(uuid, timestamptz);
drop function if exists watch_internal.live_run_is_active(uuid, uuid, uuid);
drop function if exists watch_internal.late_session_run_authorizes_coach(public.watch_attempts, uuid);
drop function if exists watch_internal.can_read_attempt(text);
drop function if exists watch_internal.can_write_attempt(text, boolean);

-- Resolve an offline-minted alias to its canonical live attempt_id (P0-1)
create or replace function watch_internal.resolve_attempt_id(p_attempt_id text)
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    (select a.canonical_attempt_id from public.watch_attempt_aliases a where a.alias_attempt_id = p_attempt_id),
    p_attempt_id
  );
$$;

-- Shared DST/midnight-safe booking time window check:
-- - Enforces p_at >= slot_start - 30m even when an open session_runs row exists (blocks early forging).
-- - An actively open session_runs row overrides any earlier ended run in the same slot (P1-3)
--   and extends live viewing overtime to slot_end + 60m (P1-4).
-- - Without an open session_runs row, an ended run closes access; otherwise [slot_start - 30m, slot_end + 15m].
create or replace function watch_internal.booking_window_active(
  p_trainer_id uuid,
  p_date date,
  p_slot_min integer,
  p_duration_min integer,
  p_at timestamptz
)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_zone text := watch_internal.business_timezone();
  v_dur int := coalesce(p_duration_min, 60);
  v_start timestamptz := ((p_date + make_interval(mins => p_slot_min))::timestamp at time zone v_zone);
  v_end   timestamptz := ((p_date + make_interval(mins => p_slot_min + v_dur))::timestamp at time zone v_zone);
  v_has_open_run boolean;
  v_has_ended_run boolean;
begin
  if p_at < v_start - interval '30 minutes' then
    return false;
  end if;

  select exists (
    select 1 from public.session_runs r
     where r.trainer_id = p_trainer_id
       and r.date = p_date
       and r.slot_min = p_slot_min
       and r.ended_at is null
       and r.started_at >= p_at - make_interval(mins => coalesce(r.duration_min, 60) + 60)
  ) into v_has_open_run;

  if v_has_open_run then
    return p_at < v_end + interval '60 minutes';
  end if;

  select exists (
    select 1 from public.session_runs r
     where r.trainer_id = p_trainer_id
       and r.date = p_date
       and r.slot_min = p_slot_min
       and r.ended_at is not null
  ) into v_has_ended_run;
  if v_has_ended_run then
    return false;
  end if;

  return p_at < v_end + interval '15 minutes';
end;
$$;

-- ONE BINDING FUNCTION:
-- Resolves active coach binding for a live Watch attempt at p_at.
-- - NEVER binds offline backfill (p_at < now() - 30m).
-- - NO unbooked substitute heuristic: booking access is ONLY for bookings.trainer_id
--   inside booking_window_active(...).
-- - If p_coach is null, also checks open coach live_day_runs started within 3 hours.
create or replace function watch_internal.resolve_attempt_binding(
  p_client uuid,
  p_date date,
  p_day text,
  p_at timestamptz default now(),
  p_coach uuid default null,
  p_booking_created_before timestamptz default null
)
returns table(
  session_coach_id uuid,
  binding_source text,
  booking_id uuid,
  live_run_id uuid
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_zone text := watch_internal.business_timezone();
  v_local_date date := (p_at at time zone v_zone)::date;
  v_cutoff timestamptz := coalesce(p_booking_created_before, p_at);
begin
  -- Never bind offline backfill to a coach
  if p_at < now() - interval '30 minutes' then
    return;
  end if;

  -- 1. Pre-existing counting booking for bookings.trainer_id inside active window
  return query
  select b.trainer_id, 'booking'::text, b.id, null::uuid
    from public.bookings b
   where b.client_id = p_client
     and (p_coach is null or b.trainer_id = p_coach)
     and b.date between (v_local_date - 1) and (v_local_date + 1)
     and b.created_at <= v_cutoff
     and public.watch_booking_counts(b.cancelled_at, b.attendance_status)
     and watch_internal.booking_window_active(b.trainer_id, b.date, b.slot_min, b.duration_min, p_at)
   order by ((b.date + make_interval(mins => b.slot_min))::timestamp at time zone v_zone) desc
   limit 1;
  if found then return; end if;

  -- 2. Open coach live_day_runs started within 3 hours (Coach started first, Watch opened mid-session)
  if p_coach is null then
    return query
    select coalesce(r.trainer_id, r.started_by), 'coach_start'::text, null::uuid, r.id
      from public.live_day_runs r
     where r.client_id = p_client
       and r.log_date = p_date
       and r.day_id = p_day
       and r.ended_at is null
       and r.started_role in ('coach', 'owner')
       and r.started_at >= p_at - interval '3 hours'
     order by r.started_at desc
     limit 1;
  end if;
end;
$$;

-- ONE AUTHORIZATION FUNCTION (sole source of truth for RLS, Realtime, and all Watch RPCs):
-- p_mode in ('read', 'write', 'finish')
create or replace function watch_internal.authorize_attempt(
  p_attempt_id text,
  p_mode text default 'read'
)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := now();
  v_canon text;
  a public.watch_attempts%rowtype;
  v_booking_ok boolean := false;
begin
  if v_uid is null or coalesce(btrim(p_attempt_id), '') = '' then
    return false;
  end if;

  v_canon := watch_internal.resolve_attempt_id(p_attempt_id);
  select * into a from public.watch_attempts where attempt_id = v_canon;
  if not found then
    return false;
  end if;

  -- Client own attempt & Owner always authorized (including offline late sync & finish)
  if v_uid = a.client_id or coalesce(public.is_owner(), false) then
    return true;
  end if;

  if not coalesce(public.is_coach(), false) then
    return false;
  end if;

  -- Coach live access requires an OPEN, NON-EXPIRED attempt
  if a.status = 'open' and a.expires_at > v_now then
    if a.session_coach_id = v_uid then
      if a.binding_source = 'booking' and a.booking_id is not null then
        if a.live_run_id is not null
           and exists (select 1 from public.live_day_runs r where r.id = a.live_run_id and r.ended_at is not null) then
          return false;
        end if;
        select exists (
          select 1 from public.bookings b
           where b.id = a.booking_id
             and b.client_id = a.client_id
             and b.trainer_id = v_uid
             and public.watch_booking_counts(b.cancelled_at, b.attendance_status)
             and watch_internal.booking_window_active(b.trainer_id, b.date, b.slot_min, b.duration_min, v_now)
        ) into v_booking_ok;
        return v_booking_ok;
      elsif a.binding_source = 'coach_start' and a.live_run_id is not null then
        return exists (
          select 1 from public.live_day_runs r
           where r.id = a.live_run_id
             and r.client_id = a.client_id
             and r.ended_at is null
             and r.started_role in ('coach', 'owner')
             and coalesce(r.trainer_id, r.started_by) = v_uid
             and r.started_at >= v_now - interval '3 hours'
        );
      end if;
    elsif a.session_coach_id is null
          and a.started_at >= v_now - interval '90 minutes' then
      -- Late-entering booking window: client started Watch just before their booking's 30m grace window opened
      return exists (
        select 1 from watch_internal.resolve_attempt_binding(
          a.client_id, a.log_date, a.day_id, v_now, v_uid, a.started_at
        ) b where b.binding_source = 'booking'
      );
    end if;
  end if;

  -- 2-hour Delayed Finish: ONLY for the exact bound session_coach_id on that exact attempt
  if p_mode = 'finish' and a.session_coach_id = v_uid then
    if (a.status = 'finished' and a.finished_at is not null and a.finished_at >= v_now - interval '2 hours')
       or (a.status = 'open' and a.expires_at >= v_now - interval '2 hours') then
      return true;
    end if;
  end if;

  return false;
end;
$$;

create or replace function watch_internal.attempt_is_watch(p_attempt_id text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(p_attempt_id, '') <> ''
     and (
       exists (select 1 from public.watch_attempts where attempt_id = p_attempt_id)
       or exists (select 1 from public.watch_attempt_aliases where alias_attempt_id = p_attempt_id)
     );
$$;

-- ONE SHARED LIVENESS RULE for open-or-join, session-open join and coach discovery (P1-3).
-- An open, non-expired attempt is "live" (joinable) when either:
--   * it had activity in the last 30 minutes, OR
--   * it is bound to a coach whose session is still active (booking window active for the
--     booked trainer, or the coach_start live_day_runs row still open and < 3h old).
-- Coach discovery uses this rule. The client can still resume their own unfinished
-- attempt after a quiet gap until it expires; see watch_open_attempt and watch_start_attempt.
create or replace function watch_internal.attempt_is_live(p_attempt_id text)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_now timestamptz := now();
  a public.watch_attempts%rowtype;
begin
  select * into a from public.watch_attempts where attempt_id = watch_internal.resolve_attempt_id(p_attempt_id);
  if not found or a.status <> 'open' or a.expires_at <= v_now then
    return false;
  end if;
  if a.last_activity_at >= v_now - interval '30 minutes' then
    return true;
  end if;
  if a.session_coach_id is null then
    return false;
  end if;
  if a.binding_source = 'booking' and a.booking_id is not null then
    if a.live_run_id is not null
       and exists (select 1 from public.live_day_runs r where r.id = a.live_run_id and r.ended_at is not null) then
      return false;
    end if;
    return exists (
      select 1 from public.bookings b
       where b.id = a.booking_id
         and b.client_id = a.client_id
         and b.trainer_id = a.session_coach_id
         and public.watch_booking_counts(b.cancelled_at, b.attendance_status)
         and watch_internal.booking_window_active(b.trainer_id, b.date, b.slot_min, b.duration_min, v_now)
    );
  elsif a.binding_source = 'coach_start' and a.live_run_id is not null then
    return exists (
      select 1 from public.live_day_runs r
       where r.id = a.live_run_id
         and r.client_id = a.client_id
         and r.ended_at is null
         and r.started_role in ('coach', 'owner')
         and coalesce(r.trainer_id, r.started_by) = a.session_coach_id
         and r.started_at >= v_now - interval '3 hours'
    );
  end if;
  return false;
end;
$$;

create or replace function watch_internal.live_run_has_open_watch(p_run_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select p_run_id is not null
     and exists (
       select 1
         from public.live_day_runs r
         join public.watch_attempts wa
           on wa.client_id = r.client_id
          and wa.log_date = r.log_date
          and wa.day_id = r.day_id
        where r.id = p_run_id
          and wa.status = 'open'
          and wa.expires_at > now()
          and wa.live_run_id = r.id
     );
$$;

-- Minimal grants on watch_internal: ONLY the RLS predicates needed by authenticated
revoke all on all functions in schema watch_internal from public, anon, authenticated;
grant execute on all functions in schema watch_internal to service_role;
grant usage on schema watch_internal to authenticated;
grant execute on function watch_internal.authorize_attempt(text, text) to authenticated;
grant execute on function watch_internal.attempt_is_watch(text) to authenticated;
grant execute on function watch_internal.live_run_has_open_watch(uuid) to authenticated;

-- =============================================================================
-- 6. RLS POLICIES ON WATCH TABLES (SELECT ONLY — ALL WRITES VIA RPCS)
-- =============================================================================
drop policy if exists watch_attempts_select on public.watch_attempts;
create policy watch_attempts_select on public.watch_attempts
  for select to authenticated
  using (watch_internal.authorize_attempt(attempt_id, 'read'));

drop policy if exists watch_live_sets_select on public.watch_live_sets;
create policy watch_live_sets_select on public.watch_live_sets
  for select to authenticated
  using (watch_internal.authorize_attempt(attempt_id, 'read'));

-- =============================================================================
-- 7. ROLLBACK-PERSISTENT GUARD TRIGGERS ON LEGACY TABLES
-- =============================================================================

-- 7a. Silent-preservation guard on client_records.data->'workoutLogs'
--     - Applies to ALL non-system writes: clients, coaches, AND owners!
--     - Preserves existing Watch-protected entries verbatim from OLD unless the current
--       transaction holds an unforgeable watch_internal.tx_log_grants row (from
--       append_watch_workout_log, watch_append_own_log, or append_workout_log).
--     - Stale client/owner/coach whole-list saves NEVER wipe Watch logs and NEVER crash.
create or replace function watch_internal.guard_client_records_watch_logs()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_txid text := pg_current_xact_id()::text;
  v_old_logs jsonb;
  v_new_logs jsonb;
  v_result jsonb;
begin
  if watch_internal.is_trusted_system() then
    return NEW;
  end if;

  v_old_logs := case when TG_OP = 'UPDATE' then coalesce(OLD.data->'workoutLogs', '[]'::jsonb) else '[]'::jsonb end;
  v_new_logs := coalesce(NEW.data->'workoutLogs', '[]'::jsonb);

  if jsonb_typeof(v_old_logs) <> 'array' then v_old_logs := '[]'::jsonb; end if;
  if jsonb_typeof(v_new_logs) <> 'array' then v_new_logs := '[]'::jsonb; end if;

  -- Fast path: workoutLogs untouched
  if v_old_logs = v_new_logs then
    return NEW;
  end if;

  -- O(N) set-based silent-preservation join (no nested loops, single watch_attempts & tx_log_grants lookup)
  with old_elems as (
    select value as val, ord, coalesce(value->>'id', '') as id
      from jsonb_array_elements(v_old_logs) with ordinality as t(value, ord)
  ),
  old_dedup as (
    select distinct on (id) id, val, ord
      from old_elems
     where id <> ''
     order by id, ord
  ),
  new_elems as (
    select value as val, ord, coalesce(value->>'id', '') as id
      from jsonb_array_elements(v_new_logs) with ordinality as t(value, ord)
  ),
  watch_ids as (
    select wa.attempt_id as id
      from public.watch_attempts wa
     where wa.client_id = NEW.profile_id
       and wa.attempt_id in (
         select id from new_elems where id <> ''
         union
         select id from old_dedup
       )
    union
    select al.alias_attempt_id as id
      from public.watch_attempt_aliases al
     where al.client_id = NEW.profile_id
  ),
  granted_ids as (
    select g.attempt_id as id
      from watch_internal.tx_log_grants g
     where g.txid = v_txid
       and g.client_id = NEW.profile_id
  ),
  new_ranked as (
    select n.*,
           row_number() over (partition by n.id order by n.ord) as dup_rank
      from new_elems n
  ),
  resolved_new as (
    select n.ord as sort_ord,
           case
             when not (
               coalesce((n.val->>'watchShared')::boolean, false)
               or coalesce((o.val->>'watchShared')::boolean, false)
               or (w.id is not null)
             ) then n.val
             when n.id <> '' and n.dup_rank > 1 then null::jsonb
             when g.id is not null then n.val
             when o.val is not null then o.val
             else null::jsonb
           end as out_val
      from new_ranked n
      left join old_dedup o on o.id = n.id
      left join watch_ids w on w.id = n.id
      left join granted_ids g on g.id = n.id
  ),
  missing_old as (
    select o.ord as sort_ord,
           o.val as out_val
      from old_dedup o
      left join watch_ids w on w.id = o.id
     where (coalesce((o.val->>'watchShared')::boolean, false) or w.id is not null)
       and not exists (select 1 from new_elems n where n.id = o.id)
  ),
  combined as (
    select 1 as grp, sort_ord, out_val from resolved_new where out_val is not null
    union all
    select 2 as grp, sort_ord, out_val from missing_old
  )
  select coalesce(jsonb_agg(out_val order by grp, sort_ord), '[]'::jsonb)
    into v_result
    from combined;

  NEW.data := jsonb_set(coalesce(NEW.data, '{}'::jsonb), '{workoutLogs}', v_result, true);
  return NEW;
end;
$$;

drop trigger if exists trg_client_records_protect_watch_logs on public.client_records;
create trigger trg_client_records_protect_watch_logs
  before insert or update on public.client_records
  for each row execute function watch_internal.guard_client_records_watch_logs();

-- 7b. Guard live_set_logs against any non-client/non-owner mutation of Watch-linked rows
create or replace function watch_internal.guard_live_set_logs_watch()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_client uuid := coalesce(NEW.client_id, OLD.client_id);
begin
  if watch_internal.is_trusted_system()
     or coalesce(public.is_owner(), false)
     or v_uid = v_client then
    return coalesce(NEW, OLD);
  end if;

  if (TG_OP in ('UPDATE', 'DELETE') and watch_internal.attempt_is_watch(OLD.attempt_id))
     or (TG_OP in ('INSERT', 'UPDATE') and watch_internal.attempt_is_watch(NEW.attempt_id)) then
    raise exception 'Not allowed to modify protected Watch set logs.';
  end if;

  return coalesce(NEW, OLD);
end;
$$;

drop trigger if exists trg_live_set_logs_protect_watch on public.live_set_logs;
create trigger trg_live_set_logs_protect_watch
  before insert or update or delete on public.live_set_logs
  for each row execute function watch_internal.guard_live_set_logs_watch();

-- 7c. Guard live_day_runs:
--     - Always prevents coach impersonation (forged started_role / started_by / trainer_id).
--     - Blocks active-run takeover ONLY when the existing run has an OPEN bound Watch attempt!
--     - Clients WITHOUT an active Watch attempt keep 100% today's live_day_runs handoff behavior!
create or replace function watch_internal.guard_live_day_runs()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_has_watch boolean;
begin
  if watch_internal.is_trusted_system() or coalesce(public.is_owner(), false) then
    return coalesce(NEW, OLD);
  end if;

  if TG_OP = 'DELETE' then
    raise exception 'Not allowed.';
  end if;

  if TG_OP = 'INSERT' then
    if v_uid = NEW.client_id then
      if NEW.started_role <> 'client' or NEW.started_by is distinct from v_uid or NEW.trainer_id is not null then
        raise exception 'Not allowed.';
      end if;
      return NEW;
    elsif coalesce(public.is_coach(), false) then
      if NEW.started_role <> 'coach' or NEW.started_by is distinct from v_uid or NEW.trainer_id is distinct from v_uid then
        raise exception 'Not allowed.';
      end if;
      -- Block takeover ONLY if another coach's fresh open run has an OPEN bound Watch attempt
      if exists (
        select 1 from public.live_day_runs r
         where r.client_id = NEW.client_id
           and r.log_date = NEW.log_date
           and r.day_id = NEW.day_id
           and r.ended_at is null
           and r.started_role in ('coach', 'owner')
           and coalesce(r.trainer_id, r.started_by) is distinct from v_uid
           and r.started_at >= now() - interval '3 hours'
           and watch_internal.live_run_has_open_watch(r.id)
      ) then
        raise exception 'Another coach is already running this session.';
      end if;
      return NEW;
    else
      raise exception 'Not allowed.';
    end if;
  end if;

  if TG_OP = 'UPDATE' then
    -- P1-1: the app closes every OTHER day's live_day_runs with a direct table update when the
    -- first set of another day is logged (LiveActivity.closeOtherDays). That is browsing/switching,
    -- not ending this workout, so a direct close of a run that still has an open Watch attempt is
    -- ignored. Explicit ends go through end_live_logs / end_open_live_days, which set
    -- watch.explicit_end for the transaction and are unaffected.
    if OLD.ended_at is null
       and NEW.ended_at is not null
       and not watch_internal.explicit_end_active()
       and watch_internal.live_run_has_open_watch(OLD.id) then
      NEW.ended_at := null;
    end if;

    if NEW.client_id is distinct from OLD.client_id
       or NEW.log_date is distinct from OLD.log_date
       or NEW.day_id is distinct from OLD.day_id then
      raise exception 'Not allowed.';
    end if;

    if v_uid = OLD.client_id then
      if NEW.started_by is distinct from OLD.started_by
         or NEW.started_role is distinct from OLD.started_role
         or NEW.trainer_id is distinct from OLD.trainer_id then
        raise exception 'Not allowed.';
      end if;
      return NEW;
    elsif coalesce(public.is_coach(), false) then
      v_has_watch := watch_internal.live_run_has_open_watch(OLD.id);
      if v_has_watch then
        -- Watch-bound run: cannot reassign identity or close another coach's fresh run
        if NEW.started_by is distinct from OLD.started_by
           or NEW.started_role is distinct from OLD.started_role
           or NEW.trainer_id is distinct from OLD.trainer_id then
          raise exception 'Not allowed.';
        end if;
        if (OLD.started_role = 'coach' and coalesce(OLD.trainer_id, OLD.started_by) = v_uid)
           or OLD.started_role = 'client'
           or OLD.started_at < now() - interval '3 hours' then
          return NEW;
        end if;
        raise exception 'Another coach is already running this session.';
      else
        -- No-Watch run: preserve today's ordinary coach handoff, still preventing impersonation
        if NEW.started_role is distinct from OLD.started_role
           or NEW.started_by is distinct from OLD.started_by
           or NEW.trainer_id is distinct from OLD.trainer_id then
          if NEW.started_role <> 'coach' or NEW.started_by is distinct from v_uid or NEW.trainer_id is distinct from v_uid then
            raise exception 'Not allowed.';
          end if;
        end if;
        return NEW;
      end if;
    else
      raise exception 'Not allowed.';
    end if;
  end if;

  return NEW;
end;
$$;

drop trigger if exists trg_live_day_runs_guard on public.live_day_runs;
create trigger trg_live_day_runs_guard
  before insert or update or delete on public.live_day_runs
  for each row execute function watch_internal.guard_live_day_runs();

-- Tighten live_day_runs RLS (matches trigger: Watch-bound runs locked, no-Watch handoffs preserved)
drop policy if exists live_day_runs_rw on public.live_day_runs;
drop policy if exists live_day_runs_select on public.live_day_runs;
drop policy if exists live_day_runs_insert on public.live_day_runs;
drop policy if exists live_day_runs_update on public.live_day_runs;
drop policy if exists live_day_runs_delete on public.live_day_runs;
create policy live_day_runs_select on public.live_day_runs
  for select to authenticated
  using (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or coach_works_with_client(client_id)
  );
create policy live_day_runs_insert on public.live_day_runs
  for insert to authenticated
  with check (
    (client_id = (select auth.uid()) and started_role = 'client' and started_by = (select auth.uid()) and trainer_id is null)
    or (select public.is_owner())
    or (public.is_coach() and coach_works_with_client(client_id)
        and started_role = 'coach' and started_by = (select auth.uid()) and trainer_id = (select auth.uid()))
  );
create policy live_day_runs_update on public.live_day_runs
  for update to authenticated
  using (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or (public.is_coach() and coach_works_with_client(client_id) and (
      not watch_internal.live_run_has_open_watch(id)
      or (started_role = 'coach' and coalesce(trainer_id, started_by) = (select auth.uid()))
      or started_role = 'client'
      or started_at < now() - interval '3 hours'
    ))
  )
  with check (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or (public.is_coach() and coach_works_with_client(client_id) and (
      not watch_internal.live_run_has_open_watch(id)
      or (started_role = 'coach' and coalesce(trainer_id, started_by) = (select auth.uid()))
      or started_role = 'client'
      or started_at < now() - interval '3 hours'
    ))
  );
create policy live_day_runs_delete on public.live_day_runs
  for delete to authenticated
  using ((select public.is_owner()));

drop policy if exists live_set_logs_rw on public.live_set_logs;
create policy live_set_logs_rw on public.live_set_logs
  for all to authenticated
  using (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or (
      coach_works_with_client(client_id)
      and (attempt_id is null or not watch_internal.attempt_is_watch(attempt_id))
    )
  )
  with check (
    client_id = (select auth.uid())
    or (select public.is_owner())
    or (
      coach_works_with_client(client_id)
      and (attempt_id is null or not watch_internal.attempt_is_watch(attempt_id))
    )
  );

revoke all on public.live_day_runs, public.live_set_logs, public.client_records from anon;

-- =============================================================================
-- 8. EXPLICIT ATTEMPT LIFECYCLE & SYNC RPCS
-- =============================================================================

-- 8a. Atomic idempotent "open or join" Watch workout attempt (P0-1):
--     - If p_attempt_id already exists (directly or as an alias), validates client ownership and returns canonical row.
--     - If p_started_at < now() - 30m (offline backfill), creates status='backfill' unbound (never disturbs live attempt).
--     - For live attempts:
--       * Expires any already-expired open attempt (stamping both watch_attempts and watch_live_sets.ended_at).
--       * If an active non-expired open attempt exists for the SAME (client_id, log_date, day_id):
--         NEVER ends it! Returns that canonical attempt; if caller passed an offline-minted p_attempt_id,
--         records a server-side alias in watch_attempt_aliases so both devices converge seamlessly!
--       * If an active open attempt exists for a DIFFERENT (log_date, day_id):
--         Cleanly ends that prior day's attempt (and its watch_live_sets) and starts the new day's attempt.
drop function if exists public.watch_start_attempt(uuid, date, text, text, text);
drop function if exists public.watch_start_attempt(uuid, date, text, text, text, timestamptz);

create or replace function watch_internal.coach_session_bindable(
  p_client uuid, p_date date, p_day text, p_now timestamptz
) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (
    select 1 from watch_internal.resolve_attempt_binding(p_client, p_date, p_day, p_now, null, p_now)
  );
$$;
revoke all on function watch_internal.coach_session_bindable(uuid, date, text, timestamptz) from public, anon, authenticated;

create or replace function public.watch_start_attempt(
  p_client uuid,
  p_date date,
  p_day text,
  p_program text default null,
  p_attempt_id text default null,
  p_started_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_req_id text := nullif(btrim(coalesce(p_attempt_id, '')), '');
  v_attempt_id text;
  v_existing public.watch_attempts%rowtype;
  v_open public.watch_attempts%rowtype;
  v_alias public.watch_attempt_aliases%rowtype;
  v_now timestamptz := now();
  v_started timestamptz := least(coalesce(p_started_at, v_now), v_now + interval '5 minutes');
  v_is_backfill boolean := v_started < (v_now - interval '30 minutes');
  v_bind record;
  v_coach uuid := null;
  v_source text := null;
  v_booking_id uuid := null;
  v_run_id uuid := null;
begin
  if v_uid is null or p_client is null or p_date is null or coalesce(btrim(p_day), '') = '' then
    raise exception 'Not allowed.';
  end if;

  -- Only the client themselves (Watch / iPhone) or owner creates Watch attempts.
  -- Coaches NEVER create Watch attempts for clients without a Watch!
  if v_uid is distinct from p_client and not coalesce(public.is_owner(), false) then
    raise exception 'Not allowed.';
  end if;

  -- Fixed lock ordering (watch_client first, then watch_attempt) prevents deadlocks & cross-account collisions!
  perform pg_advisory_xact_lock(hashtext('watch_client:' || p_client::text));
  if v_req_id is not null then
    perform pg_advisory_xact_lock(hashtext('watch_attempt:' || v_req_id));

    -- Check existing alias first
    select * into v_alias from public.watch_attempt_aliases where alias_attempt_id = v_req_id;
    if found then
      if v_alias.client_id is distinct from p_client then
        raise exception 'Not allowed.';
      end if;
      select * into v_existing from public.watch_attempts where attempt_id = v_alias.canonical_attempt_id;
      select * into v_existing from public.watch_attempts where attempt_id = v_existing.attempt_id;
      return to_jsonb(v_existing) || jsonb_build_object('aliased_from', v_req_id);
    end if;

    -- Check existing attempt directly
    select * into v_existing from public.watch_attempts where attempt_id = v_req_id for update;
    if found then
      if v_existing.client_id is distinct from p_client then
        raise exception 'Not allowed.';
      end if;
      if not (
        v_existing.status = 'open'
        and v_existing.session_coach_id is null
        and not watch_internal.attempt_is_live(v_existing.attempt_id)
        and watch_internal.coach_session_bindable(p_client, p_date, p_day, now())
      ) then
        return to_jsonb(v_existing);
      end if;
    end if;
  end if;

  if v_is_backfill then
    -- Offline backfill: never bind to a coach, never alias onto or disturb any newer live open attempt
    if v_req_id is not null and exists (
    select 1 from public.watch_attempts where attempt_id = v_req_id and status in ('ended', 'finished')
  ) then
    v_attempt_id := gen_random_uuid()::text;
  else
    v_attempt_id := coalesce(v_req_id, gen_random_uuid()::text);
  end if;
    insert into public.watch_attempts (
      attempt_id, client_id, log_date, day_id, program_id, status,
      session_coach_id, binding_source, booking_id, live_run_id, bound_at,
      started_by, started_at, last_activity_at, expires_at, updated_at
    ) values (
      v_attempt_id, p_client, p_date, p_day, p_program, 'backfill',
      null, null, null, null, null,
      v_uid, v_started, v_started, v_started + interval '3 hours', v_now
    )
    on conflict (attempt_id) do nothing;

    select * into v_existing from public.watch_attempts where attempt_id = v_attempt_id;
    if not found or v_existing.client_id is distinct from p_client then
      raise exception 'Not allowed.';
    end if;
    return to_jsonb(v_existing);
  end if;

  -- Live attempt: first expire any already-expired open attempt (and stamp its watch_live_sets.ended_at!)
  update public.watch_live_sets s
     set ended_at = coalesce(s.ended_at, v_now)
    from public.watch_attempts a
   where s.attempt_id = a.attempt_id
     and a.client_id = p_client
     and a.status = 'open'
     and a.expires_at <= v_now
     and s.ended_at is null;

  update public.watch_attempts
     set status = 'ended',
         ended_at = coalesce(ended_at, expires_at),
         updated_at = v_now
   where client_id = p_client
     and status = 'open'
     and expires_at <= v_now;

  -- Check the client's open attempt for THIS program day only. Other days' open attempts
  -- are never touched (browsing or starting another day cannot end a live workout).
  select * into v_open
    from public.watch_attempts
   where client_id = p_client
     and log_date = p_date
     and day_id = p_day
     and status = 'open'
     and expires_at > v_now
   limit 1
   for update;

  if found then
    -- Resume rule: an unfinished open attempt stays one workout until it expires
    -- or is finished. A 30-minute idle gap (a long cardio block) does not split
    -- it when the client reopens and continues the same pinned id, or when the
    -- client resumes without minting a new id.
    -- A different new id after more than 30 minutes of idle on an unbound
    -- attempt is a separate workout: end the abandoned one, then create.
    -- Coach discovery still uses attempt_is_live, so an idle private workout
    -- is not shown to a coach.
    if not (
         v_open.session_coach_id is null
         and not watch_internal.attempt_is_live(v_open.attempt_id)
         and watch_internal.coach_session_bindable(p_client, p_date, p_day, v_now)
       )
       and (
         (v_req_id is not null and v_req_id = v_open.attempt_id)
         or v_req_id is null
         or watch_internal.attempt_is_live(v_open.attempt_id)
         or v_open.last_activity_at >= v_now - interval '30 minutes'
         or v_open.session_coach_id is not null
       ) then
      if v_req_id is not null and v_req_id <> v_open.attempt_id then
        insert into public.watch_attempt_aliases (alias_attempt_id, canonical_attempt_id, client_id)
        values (v_req_id, v_open.attempt_id, p_client)
        on conflict (alias_attempt_id) do nothing;
        select * into v_alias from public.watch_attempt_aliases where alias_attempt_id = v_req_id;
        if not found or v_alias.client_id is distinct from p_client then
          raise exception 'Not allowed.';
        end if;
        select * into v_open from public.watch_attempts where attempt_id = v_open.attempt_id;
        return to_jsonb(v_open) || jsonb_build_object('aliased_from', v_req_id);
      end if;
      select * into v_open from public.watch_attempts where attempt_id = v_open.attempt_id;
      return to_jsonb(v_open);
    end if;
    update public.watch_attempts
       set status = 'ended', ended_at = coalesce(ended_at, v_now), updated_at = v_now
     where attempt_id = v_open.attempt_id;
    update public.watch_live_sets
       set ended_at = coalesce(ended_at, v_now)
     where attempt_id = v_open.attempt_id and ended_at is null;
  end if;

  -- Create brand-new live attempt for (p_date, p_day)
  v_attempt_id := coalesce(v_req_id, gen_random_uuid()::text);

  -- Resolve active coach binding via the SINGLE binding function
  select * into v_bind
    from watch_internal.resolve_attempt_binding(p_client, p_date, p_day, v_now, null, v_now)
   limit 1;
  if found then
    v_coach := v_bind.session_coach_id;
    v_source := v_bind.binding_source;
    v_booking_id := v_bind.booking_id;
    v_run_id := v_bind.live_run_id;
  end if;

  insert into public.watch_attempts (
    attempt_id, client_id, log_date, day_id, program_id, status,
    session_coach_id, binding_source, booking_id, live_run_id, bound_at,
    started_by, started_at, last_activity_at, expires_at, updated_at
  ) values (
    v_attempt_id, p_client, p_date, p_day, p_program, 'open',
    v_coach, v_source, v_booking_id, v_run_id,
    case when v_coach is not null then v_now else null end,
    v_uid, v_started, v_now, v_now + interval '3 hours', v_now
  )
  on conflict (attempt_id) do nothing;

  select * into v_existing from public.watch_attempts where attempt_id = v_attempt_id;
  if not found or v_existing.client_id is distinct from p_client then
    raise exception 'Not allowed.';
  end if;
  select * into v_existing from public.watch_attempts where attempt_id = v_attempt_id;
  if v_existing.live_run_id is null then
    update public.watch_attempts a
       set live_run_id = r.id, updated_at = now()
      from public.live_day_runs r
     where a.attempt_id = v_existing.attempt_id
       and r.client_id = a.client_id
       and r.log_date = a.log_date
       and r.day_id = a.day_id
       and r.ended_at is null
       and (
         r.started_role = 'client'
         or (a.session_coach_id is not null and coalesce(r.trainer_id, r.started_by) = a.session_coach_id)
       );
    select * into v_existing from public.watch_attempts where attempt_id = v_attempt_id;
  end if;
  if v_req_id is not null and v_req_id <> v_attempt_id then
    insert into public.watch_attempt_aliases (alias_attempt_id, canonical_attempt_id, client_id)
    values (v_req_id, v_attempt_id, p_client)
    on conflict (alias_attempt_id) do nothing;
  end if;
  return to_jsonb(v_existing);
end;
$$;
revoke all on function public.watch_start_attempt(uuid, date, text, text, text, timestamptz) from public, anon, authenticated;
grant execute on function public.watch_start_attempt(uuid, date, text, text, text, timestamptz) to authenticated, service_role;


-- 8b. Session-open join / coach discovery: returns the client's SINGLE current open attempt.
--     - Applies the 30-min idle recency cutoff ONLY to unbound attempts (a.session_coach_id IS NULL) (P1-2).
--     - Explicitly bound attempts (a.session_coach_id = v_uid) remain discoverable for their full open lifetime!
create or replace function public.watch_open_attempt(
  p_client uuid,
  p_date date,
  p_day text
)
returns text
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_attempt text;
begin
  if v_uid is null or p_client is null or p_date is null or coalesce(btrim(p_day), '') = '' then
    return null;
  end if;

  -- Uses partial unique index watch_attempts_one_open_per_client_idx (at most 1 row per client)
  select a.attempt_id into v_attempt
    from public.watch_attempts a
   where a.client_id = p_client
     and a.status = 'open'
     and a.log_date = p_date
     and a.day_id = p_day
     and a.expires_at > now()
     and (
       -- The client (and owner) can resume their own unfinished workout after
       -- a quiet gap. A coach only discovers an attempt that is still live.
       a.client_id = v_uid
       or coalesce(public.is_owner(), false)
       or watch_internal.attempt_is_live(a.attempt_id)
     )
     and not (
       a.session_coach_id is null
       and not watch_internal.attempt_is_live(a.attempt_id)
       and watch_internal.coach_session_bindable(a.client_id, a.log_date, a.day_id, now())
     )
     and watch_internal.authorize_attempt(a.attempt_id, 'read')
   limit 1;

  return v_attempt;
end;
$$;
revoke all on function public.watch_open_attempt(uuid, date, text) from public, anon, authenticated;
grant execute on function public.watch_open_attempt(uuid, date, text) to authenticated, service_role;

-- 8c. Internal core set upsert
--     - Resolves server-side aliases (P0-1) so offline-minted live IDs converge onto the canonical live attempt!
--     - Validates/clamps p_at: defaults NULL to now(), clamps future timestamps to now() + 5m.
--     - Client-own late sync ALWAYS succeeds (even after expires_at or ended/backfill) without reopening.
--     - Late-binding coach ALWAYS resolves and stores booking_id via resolve_attempt_binding.
--     - Returns flat client-expected response fields (applied, conflict, revision, attempt_id,
--       exercise_name, set_num, bilateral + unilateral values/_at/_cleared) plus 'row'.
create or replace function watch_internal.upsert_watch_set_core(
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
  v_uid uuid := auth.uid();
  v_now timestamptz := now();
  v_at timestamptz := least(coalesce(p_at, v_now), v_now + interval '5 minutes');
  v_canon_id text;
  v_started_json jsonb;
  v_attempt public.watch_attempts%rowtype;
  v_row public.watch_live_sets%rowtype;
  v_bind record;
  v_applied boolean := false;
  v_is_clear boolean := coalesce(p_cleared, false) or (p_value is null and coalesce(p_text, '') = '');
  v_is_client_or_owner boolean := (v_uid = p_client or coalesce(public.is_owner(), false));
begin
  if v_uid is null or coalesce(btrim(p_attempt), '') = '' then
    raise exception 'A workout needs an id.';
  end if;
  if p_field not in (
    'reps', 'weight', 'time', 'distance',
    'firstSideReps', 'otherSideReps', 'firstSideWeight', 'otherSideWeight',
    'firstSideTime', 'otherSideTime', 'completed'
  ) then
    raise exception 'unknown field %', p_field;
  end if;
  if p_set is null or p_set < 1 then
    raise exception 'Invalid set number.';
  end if;

  v_canon_id := watch_internal.resolve_attempt_id(btrim(p_attempt));
  select * into v_attempt from public.watch_attempts where attempt_id = v_canon_id for update;
  if not found then
    if not v_is_client_or_owner then
      raise exception 'Not allowed.';
    end if;
    -- Atomic open-or-join (aliases offline-minted live IDs onto same-day live attempt; keeps backfill unbound!)
    v_started_json := public.watch_start_attempt(p_client, p_date, p_day, p_program, btrim(p_attempt), v_at);
    v_canon_id := v_started_json->>'attempt_id';
    select * into v_attempt from public.watch_attempts where attempt_id = v_canon_id for update;
  end if;

  if v_attempt.client_id is distinct from p_client then
    raise exception 'Not allowed.';
  end if;
  if not watch_internal.authorize_attempt(v_canon_id, 'write') then
    raise exception 'Not allowed.';
  end if;

  -- Coaches require an active open non-expired attempt; clients/owners can ALWAYS sync late/offline sets
  if not v_is_client_or_owner then
    if v_attempt.status <> 'open' or v_attempt.expires_at <= v_now then
      raise exception 'Attempt is no longer open.';
    end if;
  end if;

  -- If a late-binding booked coach authorized this write, persist BOTH session_coach_id AND booking_id!
  if not v_is_client_or_owner and coalesce(public.is_coach(), false) and v_attempt.session_coach_id is distinct from v_uid then
    select * into v_bind
      from watch_internal.resolve_attempt_binding(
        v_attempt.client_id, v_attempt.log_date, v_attempt.day_id, v_now, v_uid, v_attempt.started_at
      )
     where binding_source = 'booking'
     limit 1;
    if not found or v_bind.booking_id is null then
      raise exception 'Not allowed.';
    end if;
    update public.watch_attempts
       set session_coach_id = v_uid,
           binding_source = 'booking',
           booking_id = v_bind.booking_id,
           bound_at = coalesce(bound_at, v_now),
           last_activity_at = v_now,
           expires_at = v_now + interval '3 hours',
           updated_at = v_now
     where attempt_id = v_canon_id;
  elsif v_attempt.status = 'open' and v_attempt.expires_at > v_now then
    -- Only extend activity/expiry for currently active open attempts (never reopen ended/backfill!)
    update public.watch_attempts
       set last_activity_at = v_now,
           expires_at = v_now + interval '3 hours',
           updated_at = v_now
     where attempt_id = v_canon_id;
  else
    update public.watch_attempts
       set updated_at = v_now
     where attempt_id = v_canon_id;
  end if;

  insert into public.watch_live_sets (
    attempt_id, client_id, log_date, day_id, program_id, exercise_name, set_num
  ) values (
    v_attempt.attempt_id, v_attempt.client_id, v_attempt.log_date, v_attempt.day_id,
    coalesce(v_attempt.program_id, p_program), p_exercise, p_set
  )
  on conflict (attempt_id, exercise_name, set_num) do nothing;

  select * into v_row
    from public.watch_live_sets
   where attempt_id = v_attempt.attempt_id and exercise_name = p_exercise and set_num = p_set
   for update;

  if p_field = 'reps' then
    if v_row.reps_at is null or v_row.reps_at < v_at or (v_row.reps_at = v_at and v_is_clear and not v_row.reps_cleared) then
      update public.watch_live_sets
         set reps = case when v_is_clear then null else p_value::int end,
             reps_at = v_at, reps_by = v_uid, reps_cleared = v_is_clear,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  elsif p_field = 'weight' then
    if v_row.weight_at is null or v_row.weight_at < v_at or (v_row.weight_at = v_at and v_is_clear and not v_row.weight_cleared) then
      update public.watch_live_sets
         set weight = case when v_is_clear then null else p_value end,
             weight_at = v_at, weight_by = v_uid, weight_cleared = v_is_clear,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  elsif p_field = 'time' then
    if v_row.time_at is null or v_row.time_at < v_at or (v_row.time_at = v_at and v_is_clear and not v_row.time_cleared) then
      update public.watch_live_sets
         set time_text = case when v_is_clear then null else p_text end,
             time_at = v_at, time_by = v_uid, time_cleared = v_is_clear,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  elsif p_field = 'distance' then
    if v_row.distance_at is null or v_row.distance_at < v_at or (v_row.distance_at = v_at and v_is_clear and not v_row.distance_cleared) then
      update public.watch_live_sets
         set distance_text = case when v_is_clear then null else p_text end,
             distance_at = v_at, distance_by = v_uid, distance_cleared = v_is_clear,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  elsif p_field = 'firstSideReps' then
    if v_row.first_side_reps_at is null or v_row.first_side_reps_at < v_at or (v_row.first_side_reps_at = v_at and v_is_clear and not v_row.first_side_reps_cleared) then
      update public.watch_live_sets
         set first_side_reps = case when v_is_clear then null else p_value::int end,
             first_side_reps_at = v_at, first_side_reps_by = v_uid, first_side_reps_cleared = v_is_clear,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  elsif p_field = 'otherSideReps' then
    if v_row.other_side_reps_at is null or v_row.other_side_reps_at < v_at or (v_row.other_side_reps_at = v_at and v_is_clear and not v_row.other_side_reps_cleared) then
      update public.watch_live_sets
         set other_side_reps = case when v_is_clear then null else p_value::int end,
             other_side_reps_at = v_at, other_side_reps_by = v_uid, other_side_reps_cleared = v_is_clear,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  elsif p_field = 'firstSideWeight' then
    if v_row.first_side_weight_at is null or v_row.first_side_weight_at < v_at or (v_row.first_side_weight_at = v_at and v_is_clear and not v_row.first_side_weight_cleared) then
      update public.watch_live_sets
         set first_side_weight = case when v_is_clear then null else p_value end,
             first_side_weight_at = v_at, first_side_weight_by = v_uid, first_side_weight_cleared = v_is_clear,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  elsif p_field = 'otherSideWeight' then
    if v_row.other_side_weight_at is null or v_row.other_side_weight_at < v_at or (v_row.other_side_weight_at = v_at and v_is_clear and not v_row.other_side_weight_cleared) then
      update public.watch_live_sets
         set other_side_weight = case when v_is_clear then null else p_value end,
             other_side_weight_at = v_at, other_side_weight_by = v_uid, other_side_weight_cleared = v_is_clear,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  elsif p_field = 'firstSideTime' then
    if v_row.first_side_time_at is null or v_row.first_side_time_at < v_at or (v_row.first_side_time_at = v_at and v_is_clear and not v_row.first_side_time_cleared) then
      update public.watch_live_sets
         set first_side_time = case when v_is_clear then null else p_text end,
             first_side_time_at = v_at, first_side_time_by = v_uid, first_side_time_cleared = v_is_clear,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  elsif p_field = 'otherSideTime' then
    if v_row.other_side_time_at is null or v_row.other_side_time_at < v_at or (v_row.other_side_time_at = v_at and v_is_clear and not v_row.other_side_time_cleared) then
      update public.watch_live_sets
         set other_side_time = case when v_is_clear then null else p_text end,
             other_side_time_at = v_at, other_side_time_by = v_uid, other_side_time_cleared = v_is_clear,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  elsif p_field = 'completed' then
    if v_row.completed_at is null or v_row.completed_at < v_at then
      update public.watch_live_sets
         set completed = (not v_is_clear and coalesce(p_value, 0) <> 0),
             completed_at = v_at, completed_by = v_uid,
             revision = revision + 1, updated_at = v_now
       where id = v_row.id returning * into v_row;
      v_applied := true;
    end if;
  end if;

  return to_jsonb(v_row) || jsonb_build_object(
    'applied', v_applied,
    'conflict', not v_applied,
    'row', to_jsonb(v_row)
  );
end;
$$;
revoke all on function watch_internal.upsert_watch_set_core(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon, authenticated;
grant execute on function watch_internal.upsert_watch_set_core(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) to service_role;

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
  if auth.uid() is null then raise exception 'Not allowed.'; end if;
  return watch_internal.upsert_watch_set_core(
    auth.uid(), p_date, p_day, p_program, p_exercise, p_set,
    p_field, p_value, p_at, p_attempt, p_text, p_cleared
  );
end;
$$;
revoke all on function public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon, authenticated;
grant execute on function public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) to authenticated, service_role;

create or replace function public.watch_upsert_coach_set(
  p_client uuid, p_date date, p_day text, p_program text, p_exercise text, p_set integer,
  p_field text, p_value numeric, p_at timestamptz, p_attempt text,
  p_text text default null, p_cleared boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null or p_client is null then
    raise exception 'Not allowed.';
  end if;
  if not coalesce(public.is_owner(), false) and not coalesce(public.is_coach(), false) then
    raise exception 'Not allowed.';
  end if;
  return watch_internal.upsert_watch_set_core(
    p_client, p_date, p_day, p_program, p_exercise, p_set,
    p_field, p_value, p_at, p_attempt, p_text, p_cleared
  );
end;
$$;
revoke all on function public.watch_upsert_coach_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) from public, anon, authenticated;
grant execute on function public.watch_upsert_coach_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean) to authenticated, service_role;

create or replace function public.watch_end_attempt(p_attempt_id text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  a public.watch_attempts%rowtype;
begin
  if auth.uid() is null or coalesce(btrim(p_attempt_id), '') = '' then
    raise exception 'Not allowed.';
  end if;

  p_attempt_id := watch_internal.resolve_attempt_id(btrim(p_attempt_id));
  select * into a from public.watch_attempts where attempt_id = p_attempt_id for update;
  if not found or not watch_internal.authorize_attempt(p_attempt_id, 'write') then
    raise exception 'Not allowed.';
  end if;

  update public.watch_attempts
     set status = case when status = 'finished' then 'finished' else 'ended' end,
         ended_at = coalesce(ended_at, now()),
         updated_at = now()
   where attempt_id = p_attempt_id
  returning * into a;

  update public.watch_live_sets
     set ended_at = coalesce(ended_at, now())
   where attempt_id = p_attempt_id and ended_at is null;

  return to_jsonb(a);
end;
$$;
revoke all on function public.watch_end_attempt(text) from public, anon, authenticated;
grant execute on function public.watch_end_attempt(text) to authenticated, service_role;

-- 8d. Finish Watch workout log (uses unforgeable watch_internal.tx_log_grants!)
--     Offline-finished attempts created here are ALWAYS unbound (session_coach_id = NULL).

create or replace function watch_internal.live_set_json(r public.watch_live_sets)
returns jsonb
language sql
immutable
as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'setNum', r.set_num,
    'completedReps', case when r.reps_cleared then null else r.reps end,
    'repsAt', r.reps_at,
    'completedWeight', case when r.weight_cleared then null else r.weight end,
    'weightAt', r.weight_at,
    'completedTime', case when r.time_cleared then null else r.time_text end,
    'timeAt', r.time_at,
    'completedDistance', case when r.distance_cleared then null else r.distance_text end,
    'distanceAt', r.distance_at,
    'completed', r.completed,
    'setLoggedAt', r.completed_at,
    'clearedFields', (
      select coalesce(jsonb_agg(f), '[]'::jsonb) from unnest(array[
        case when r.reps_cleared then 'completedReps' end,
        case when r.weight_cleared then 'completedWeight' end,
        case when r.time_cleared then 'completedTime' end,
        case when r.distance_cleared then 'completedDistance' end
      ]) f where f is not null
    )
  ));
$$;

create or replace function watch_internal.overlay_live_sets(p_attempt_id text, p_entry jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_exercises jsonb := coalesce(p_entry->'exercises', '[]'::jsonb);
  r public.watch_live_sets%rowtype;
  v_ex jsonb;
  v_sets jsonb;
  v_set jsonb;
  v_live jsonb;
  v_ei int;
  v_si int;
  v_found_ex boolean;
  v_found_set boolean;
  v_new_ex jsonb;
begin
  if jsonb_typeof(v_exercises) <> 'array' then
    v_exercises := '[]'::jsonb;
  end if;
  for r in
    select * from public.watch_live_sets where attempt_id = p_attempt_id
  loop
    v_live := watch_internal.live_set_json(r);
    v_found_ex := false;
    v_new_ex := '[]'::jsonb;
    for v_ei in 0 .. jsonb_array_length(v_exercises) - 1 loop
      v_ex := v_exercises->v_ei;
      if coalesce(v_ex->>'name', '') = r.exercise_name then
        v_found_ex := true;
        v_sets := case when jsonb_typeof(v_ex->'sets') = 'array' then v_ex->'sets' else '[]'::jsonb end;
        v_found_set := false;
        for v_si in 0 .. jsonb_array_length(v_sets) - 1 loop
          v_set := v_sets->v_si;
          if coalesce((v_set->>'setNum')::int, 0) = r.set_num then
            v_found_set := true;
            -- Shared merge: newer per-field stamp wins, clears stay cleared,
            -- and completed follows setLoggedAt rather than being forced true.
            v_sets := jsonb_set(v_sets, array[v_si::text], public.merge_workout_set(v_live, v_set));
          end if;
        end loop;
        if not v_found_set then
          v_sets := v_sets || jsonb_build_array(v_live);
        end if;
        v_ex := jsonb_set(v_ex, '{sets}', v_sets, true);
      end if;
      v_new_ex := v_new_ex || jsonb_build_array(v_ex);
    end loop;
    if not v_found_ex then
      v_new_ex := v_new_ex || jsonb_build_array(jsonb_build_object(
        'name', r.exercise_name,
        'sets', jsonb_build_array(v_live)
      ));
    end if;
    v_exercises := v_new_ex;
  end loop;
  return jsonb_set(p_entry, '{exercises}', v_exercises, true);
end;
$$;
revoke all on function watch_internal.overlay_live_sets(text, jsonb) from public, anon, authenticated;

create or replace function public.append_watch_workout_log(
  p_client uuid,
  p_entry jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_txid text := pg_current_xact_id()::text;
  v_now timestamptz := now();
  v_attempt_id text;
  v_attempt public.watch_attempts%rowtype;
  v_row_data jsonb;
  v_logs jsonb;
  v_merged jsonb;
  v_entry jsonb;
  v_idx int;
  v_found boolean := false;
  v_started timestamptz;
begin
  if v_uid is null or p_client is null or p_entry is null then
    raise exception 'Not allowed.';
  end if;

  v_attempt_id := nullif(btrim(coalesce(p_entry->>'id', '')), '');
  if v_attempt_id is null then
    raise exception 'A workout needs an id.';
  end if;
  -- Resolve server-side alias (if this offline-minted ID converged onto a live attempt, finish that single canonical log!)
  v_attempt_id := watch_internal.resolve_attempt_id(v_attempt_id);

  select * into v_attempt from public.watch_attempts where attempt_id = v_attempt_id for update;
  if not found then
    if v_uid = p_client or coalesce(public.is_owner(), false) then
      -- Offline finish: insert directly as finished & unbound (NEVER binds to a later coach!)
      v_started := least(coalesce(public.watch_parse_ts(p_entry->>'loggedAt'), v_now), v_now);
      insert into public.watch_attempts (
        attempt_id, client_id, log_date, day_id, program_id, status,
        session_coach_id, binding_source, booking_id, live_run_id, bound_at,
        started_by, started_at, last_activity_at, expires_at, finished_at, ended_at, updated_at
      ) values (
        v_attempt_id,
        p_client,
        coalesce(public.watch_parse_date(p_entry->>'date'), (v_started at time zone watch_internal.business_timezone())::date),
        coalesce(nullif(p_entry->>'dayId', ''), 'unknown'),
        p_entry->>'programId',
        'finished',
        null, null, null, null, null,
        v_uid, v_started, v_started, v_started + interval '3 hours', v_now, v_now, v_now
      )
      on conflict (attempt_id) do nothing;
      select * into v_attempt from public.watch_attempts where attempt_id = v_attempt_id for update;
    else
      raise exception 'Not allowed.';
    end if;
  end if;

  -- Strictly authorize against STORED attempt (never caller-supplied date/dayId!)
  if v_attempt.client_id is distinct from p_client then
    raise exception 'Not allowed.';
  end if;
  if not watch_internal.authorize_attempt(v_attempt_id, 'finish') then
    raise exception 'Not allowed.';
  end if;

  v_entry := p_entry || jsonb_build_object('id', v_attempt_id, 'watchShared', true);

  -- Fold every accepted live set into the saved log so whichever device
  -- finishes first still stores coach sets and sets the other device logged.
  v_entry := watch_internal.overlay_live_sets(v_attempt_id, v_entry);


  select data into v_row_data from public.client_records where profile_id = p_client for update;

  insert into watch_internal.tx_log_grants (txid, client_id, attempt_id)
  values (v_txid, p_client, v_attempt_id)
  on conflict do nothing;

  if v_row_data is null then
    v_logs := jsonb_build_array(v_entry);
    v_merged := v_entry;
    insert into public.client_records (profile_id, data)
    values (p_client, jsonb_build_object('workoutLogs', v_logs));
  else
    v_logs := coalesce(v_row_data->'workoutLogs', '[]'::jsonb);
    if jsonb_typeof(v_logs) <> 'array' then v_logs := '[]'::jsonb; end if;
    for v_idx in 0 .. jsonb_array_length(v_logs) - 1 loop
      if v_logs->v_idx->>'id' = v_attempt_id then
        v_merged := public.merge_workout_log(v_logs->v_idx, v_entry) || jsonb_build_object('watchShared', true);
        v_logs := jsonb_set(v_logs, array[v_idx::text], v_merged);
        v_found := true;
        exit;
      end if;
    end loop;
    if not v_found then
      v_merged := v_entry;
      v_logs := v_logs || jsonb_build_array(v_merged);
    end if;
    update public.client_records
       set data = jsonb_set(v_row_data, '{workoutLogs}', v_logs, true)
     where profile_id = p_client;
  end if;

  delete from watch_internal.tx_log_grants
   where txid = v_txid and client_id = p_client and attempt_id = v_attempt_id;

  update public.watch_attempts
     set status = 'finished',
         finished_at = coalesce(finished_at, v_now),
         ended_at = coalesce(ended_at, v_now),
         updated_at = v_now
   where attempt_id = v_attempt_id;

  update public.watch_live_sets
     set ended_at = coalesce(ended_at, v_now)
   where attempt_id = v_attempt_id and ended_at is null;

  return v_merged;
end;
$$;
revoke all on function public.append_watch_workout_log(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.append_watch_workout_log(uuid, jsonb) to authenticated, service_role;

create or replace function public.watch_append_own_log(p_entry jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null then raise exception 'Not allowed.'; end if;
  return public.append_watch_workout_log(auth.uid(), p_entry);
end;
$$;
revoke all on function public.watch_append_own_log(jsonb) from public, anon, authenticated;
grant execute on function public.watch_append_own_log(jsonb) to authenticated, service_role;

-- =============================================================================
-- 9. LEGACY RPCS (100% NO-WATCH COMPATIBILITY + WATCH PROTECTION)
-- =============================================================================

-- 9a. Single 7-arg start_live_day (p_attempt default null — zero PostgREST ambiguity with 6-arg callers):
--     - Clients WITHOUT an open bound Watch attempt keep 100% today's live_day_runs handoff behavior!
--     - NEVER creates watch_attempts for clients without a Watch!
--     - Owner Decision: binds the client's currently OPEN, RECENTLY ACTIVE, UNBOUND Watch attempt
--       (last_activity <= 30m, started <= 90m, not expired) for the same (client, date, day).
drop function if exists public.start_live_day(uuid, date, text, text, text, uuid);
drop function if exists public.start_live_day(uuid, date, text, text, text, uuid, text);
create or replace function public.start_live_day(
  p_client uuid,
  p_date date,
  p_day text,
  p_program text,
  p_role text,
  p_trainer uuid,
  p_attempt text default null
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
  v_run_is_stale boolean := false;
  v_has_watch boolean := false;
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
  -- This RPC is an explicit session transition. The closeOtherDays table update is not.
  -- Reset afterwards so a later direct table update in the same transaction stays guarded.
  perform watch_internal.mark_explicit_end();

  if coalesce(public.is_coach(), false) and not coalesce(public.is_owner(), false) and v_uid is distinct from p_client then
    if p_role <> 'coach' then raise exception 'Not allowed.'; end if;
    if p_trainer is not null and p_trainer is distinct from v_uid then
      raise exception 'Not allowed.';
    end if;
    v_trainer := v_uid;
  end if;

  -- Close OTHER days' open runs that this caller is permitted to close.
  -- Never close another day's run that still has an open Watch attempt (P1-1): starting
  -- another day must not end the first day's live Watch workout or its coach view.
  update public.live_day_runs r
     set ended_at = v_now
   where r.client_id = p_client
     and r.ended_at is null
     and (r.day_id is distinct from p_day or r.log_date is distinct from p_date)
     and not watch_internal.live_run_has_open_watch(r.id)
     and (
       v_uid = p_client
       or coalesce(public.is_owner(), false)
       or not watch_internal.live_run_has_open_watch(r.id)
       or (r.started_role = 'coach' and coalesce(r.trainer_id, r.started_by) = v_uid)
       or r.started_role = 'client'
       or r.started_at < v_now - interval '3 hours'
     );

  -- Close day-start markers ONLY for other days that no longer have an open live_day_runs row (P2-3)
  update public.live_set_logs s
     set ended_at = v_now
   where s.client_id = p_client
     and s.ended_at is null
     and s.exercise_name in ('__day_started_coach__', '__day_started_client__')
     and (s.day_id is distinct from p_day or s.log_date is distinct from p_date)
     and not exists (
       select 1 from public.live_day_runs r
        where r.client_id = s.client_id and r.log_date = s.log_date and r.day_id = s.day_id
          and r.ended_at is null
     );

  select * into v_existing
    from public.live_day_runs
   where client_id = p_client and log_date = p_date and day_id = p_day and ended_at is null
   for update;

  if found then
    v_has_watch := watch_internal.live_run_has_open_watch(v_existing.id);

    if not v_has_watch then
      -- Ordinary no-Watch client: preserve 100% today's live_day_runs handoff behavior!
      if p_role in ('coach', 'owner') then
        update public.live_day_runs
           set started_role = p_role,
               trainer_id = coalesce(v_trainer, v_uid),
               started_by = v_uid
         where id = v_existing.id;
      end if;
      v_new_id := v_existing.id;
    elsif not coalesce(public.is_owner(), false)
          and v_uid is distinct from p_client
          and v_existing.started_role in ('coach', 'owner')
          and coalesce(v_existing.trainer_id, v_existing.started_by) is distinct from v_uid then
      v_run_is_stale := v_existing.started_at < v_now - interval '3 hours'
        and not exists (
          select 1 from public.live_set_logs s
           where s.client_id = p_client and s.log_date = p_date and s.day_id = p_day
             and s.updated_at >= v_now - interval '3 hours'
        );
      if not v_run_is_stale then
        raise exception 'Another coach is already running this session.';
      end if;
      update public.live_day_runs set ended_at = v_now where id = v_existing.id;
    elsif v_existing.started_role in ('coach', 'owner')
          and (coalesce(public.is_owner(), false) or coalesce(v_existing.trainer_id, v_existing.started_by) = v_uid) then
      v_new_id := v_existing.id;
    elsif v_existing.started_role = 'client' and p_role in ('coach', 'owner') then
      update public.live_day_runs set ended_at = v_now where id = v_existing.id;
    elsif coalesce(public.is_owner(), false) and p_role in ('coach', 'owner') then
      update public.live_day_runs set ended_at = v_now where id = v_existing.id;
    else
      v_new_id := v_existing.id;
    end if;
  end if;

  if v_new_id is null then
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
  end if;

  -- Owner Decision: If a coach/owner starts a run, bind the client's SINGLE current OPEN,
  -- RECENTLY ACTIVE, UNBOUND Watch attempt (last_activity <= 30m, started <= 90m, not expired)
  -- for this exact (client, date, day). NEVER creates a Watch attempt for no-Watch clients!
  if p_role in ('coach', 'owner') then
    update public.watch_attempts
       set session_coach_id = coalesce(v_trainer, v_uid),
           binding_source = 'coach_start',
           live_run_id = v_new_id,
           bound_at = v_now,
           updated_at = v_now
     where attempt_id = (
       select a.attempt_id
         from public.watch_attempts a
        where a.client_id = p_client
          and a.status = 'open'
          and a.log_date = p_date
          and a.day_id = p_day
          and watch_internal.attempt_is_live(a.attempt_id)
          and a.session_coach_id is null
          and a.started_at >= v_now - interval '90 minutes'
          and (p_attempt is null or a.attempt_id = watch_internal.resolve_attempt_id(p_attempt))
        limit 1
     );
  end if;

  update public.watch_attempts
     set live_run_id = v_new_id,
         updated_at = v_now
   where client_id = p_client
     and log_date = p_date
     and day_id = p_day
     and status = 'open'
     and live_run_id is null
     and (
       p_role = 'client'
       or session_coach_id = coalesce(v_trainer, v_uid)
     );
  perform watch_internal.clear_explicit_end();
  return v_new_id;
end;
$$;
revoke all on function public.start_live_day(uuid, date, text, text, text, uuid, text) from public, anon, authenticated;
grant execute on function public.start_live_day(uuid, date, text, text, text, uuid, text) to authenticated, service_role;

-- 9b. Legacy upsert_live_set: 100% unchanged for no-Watch clients; blocks coaches from Watch-linked rows
create or replace function public.upsert_live_set(
  p_client uuid, p_date date, p_day text, p_program text, p_exercise text,
  p_set integer, p_field text, p_value numeric, p_at timestamptz
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_existing_attempt text;
begin
  if auth.uid() is null
     or (auth.uid() is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;
  if p_field not in ('reps', 'weight') then
    raise exception 'unknown field %', p_field;
  end if;

  select attempt_id into v_existing_attempt
    from public.live_set_logs
   where client_id = p_client and log_date = p_date and day_id = p_day
     and exercise_name = p_exercise and set_num = p_set;

  if v_existing_attempt is not null
     and watch_internal.attempt_is_watch(v_existing_attempt)
     and auth.uid() is distinct from p_client
     and not coalesce(public.is_owner(), false) then
    raise exception 'Not allowed.';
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
revoke all on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) from public, anon, authenticated;
grant execute on function public.upsert_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz) to authenticated, service_role;

-- 9c. Legacy append_workout_log:
--     - If Watch-protected AND watch_sync_capability() is on AND caller is authorized to finish
--       (client, owner, or active/delayed-finish coach), delegates directly to append_watch_workout_log!
--     - Otherwise, for coaches on an existing finished Watch log, permits LoggedTab comment-only saves
--       using exception-safe numeric/array helpers (handles "", null, missing keys).
--     - Rejects all other unauthorized Watch mutations BEFORE touching client_records.
create or replace function public.append_workout_log(p_client uuid, p_entry jsonb)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_txid text := pg_current_xact_id()::text;
  row_data jsonb;
  logs jsonb;
  entry_id text;
  old_entry jsonb := null;
  old_idx int := -1;
  i int;
  v_is_watch boolean := false;
  v_comment_only boolean := false;
  v_updated jsonb;
begin
  if v_uid is null
     or (v_uid is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;
  if p_entry is null or coalesce(btrim(p_entry->>'id'), '') = '' then
    raise exception 'A workout needs an id.';
  end if;

  -- Resolve server-side alias so an offline-minted id lands on the canonical Watch log (P1-4).
  entry_id := watch_internal.resolve_attempt_id(btrim(p_entry->>'id'));
  if entry_id is distinct from btrim(p_entry->>'id') then
    p_entry := p_entry || jsonb_build_object('id', entry_id);
  end if;
  select data into row_data from public.client_records where profile_id = p_client for update;

  if row_data is not null then
    logs := coalesce(row_data->'workoutLogs', '[]'::jsonb);
    if jsonb_typeof(logs) <> 'array' then logs := '[]'::jsonb; end if;
    for i in 0 .. jsonb_array_length(logs) - 1 loop
      if logs->i->>'id' = entry_id then
        old_entry := logs->i;
        old_idx := i;
        exit;
      end if;
    end loop;
  else
    logs := '[]'::jsonb;
  end if;

  v_is_watch := coalesce((p_entry->>'watchShared')::boolean, false)
             or coalesce((old_entry->>'watchShared')::boolean, false)
             or watch_internal.attempt_is_watch(entry_id);

  if v_is_watch then
    -- 1. Evaluate LoggedTab comment-only save FIRST (for coaches AND owner!) on any existing finished Watch log.
    --    Updates ONLY coachComment + coachCommentAt on old_entry so no top-level fields (durationMin, swaps,
    --    loggedByName) or unilateral *At timestamps are ever dropped! (P1-1)
    if old_entry is not null
       and v_uid is distinct from p_client
       and public.watch_parse_ts(p_entry->>'coachCommentAt') is not null
       and (
         public.watch_parse_ts(old_entry->>'coachCommentAt') is null
         or public.watch_parse_ts(p_entry->>'coachCommentAt') > public.watch_parse_ts(old_entry->>'coachCommentAt')
       )
       and coalesce(p_entry->>'date', '') = coalesce(old_entry->>'date', '')
       and coalesce(p_entry->>'dayId', '') = coalesce(old_entry->>'dayId', '')
       and jsonb_typeof(old_entry->'exercises') = 'array'
       and jsonb_typeof(p_entry->'exercises') = 'array'
       and jsonb_array_length(old_entry->'exercises') = jsonb_array_length(p_entry->'exercises')
       and not exists (
         select 1
           from jsonb_array_elements(old_entry->'exercises') with ordinality as oe(val, ord)
           join jsonb_array_elements(p_entry->'exercises') with ordinality as ne(val, ord) on oe.ord = ne.ord
          where coalesce(oe.val->>'name', '') is distinct from coalesce(ne.val->>'name', '')
             or (ne.val ? 'roundsCompleted' and jsonb_typeof(ne.val->'roundsCompleted') <> 'null'
                 and watch_internal.safe_int(ne.val->>'roundsCompleted') is distinct from watch_internal.safe_int(oe.val->>'roundsCompleted'))
             or jsonb_array_length(case when jsonb_typeof(oe.val->'sets') = 'array' then oe.val->'sets' else '[]'::jsonb end)
                <> jsonb_array_length(case when jsonb_typeof(ne.val->'sets') = 'array' then ne.val->'sets' else '[]'::jsonb end)
             or exists (
               select 1
                 from jsonb_array_elements(case when jsonb_typeof(oe.val->'sets') = 'array' then oe.val->'sets' else '[]'::jsonb end) with ordinality as os(sval, sord)
                 join jsonb_array_elements(case when jsonb_typeof(ne.val->'sets') = 'array' then ne.val->'sets' else '[]'::jsonb end) with ordinality as ns(sval, sord) on os.sord = ns.sord
                where coalesce(nullif(btrim(os.sval->>'completedReps'), ''), '') is distinct from coalesce(nullif(btrim(ns.sval->>'completedReps'), ''), '')
                   or watch_internal.safe_numeric(os.sval->>'completedWeight') is distinct from watch_internal.safe_numeric(ns.sval->>'completedWeight')
                   or (
                     watch_internal.safe_numeric(os.sval->>'completedWeight') is null
                     and watch_internal.safe_numeric(ns.sval->>'completedWeight') is null
                     and coalesce(nullif(btrim(os.sval->>'completedWeight'), ''), '') is distinct from coalesce(nullif(btrim(ns.sval->>'completedWeight'), ''), '')
                   )
                   -- Other set fields count as changed only when the incoming set actually carries them,
                   -- so old-build round-trips that drop time/distance/unilateral/cleared keys still comment.
                   or exists (
                     select 1 from unnest(array[
                       'completedTime', 'completedDistance',
                       'firstSideReps', 'otherSideReps', 'firstSideWeight', 'otherSideWeight',
                       'firstSideTime', 'otherSideTime', 'completed', 'clearedFields'
                     ]) k
                      where ns.sval ? k
                        and jsonb_typeof(ns.sval->k) <> 'null'
                        and (ns.sval->k) is distinct from (os.sval->k)
                        and not (
                          jsonb_typeof(ns.sval->k) = 'string' and btrim(ns.sval->>k) = ''
                          and (os.sval->k is null or jsonb_typeof(os.sval->k) = 'null')
                        )
                        and not (
                          watch_internal.safe_numeric(ns.sval->>k) is not null
                          and watch_internal.safe_numeric(ns.sval->>k) = watch_internal.safe_numeric(os.sval->>k)
                        )
                   )
             )
       ) then
      v_updated := old_entry || jsonb_build_object(
        'coachComment', case when p_entry ? 'coachComment' and jsonb_typeof(p_entry->'coachComment') <> 'null'
                             then p_entry->'coachComment' else old_entry->'coachComment' end,
        'coachCommentAt', p_entry->'coachCommentAt'
      );
      logs := jsonb_set(logs, array[old_idx::text], v_updated);
      insert into watch_internal.tx_log_grants (txid, client_id, attempt_id)
      values (v_txid, p_client, entry_id) on conflict do nothing;
      update public.client_records
         set data = jsonb_set(row_data, '{workoutLogs}', logs, true)
       where profile_id = p_client;
      delete from watch_internal.tx_log_grants
       where txid = v_txid and client_id = p_client and attempt_id = entry_id;
      return;
    end if;

    -- 2. While Watch sync is enabled, authorized actors (client, owner, or bound coach within live/2h window)
    --    delegate cleanly to append_watch_workout_log (merges via merge_workout_log + uses tx_log_grants).
    if public.watch_sync_capability()
       and (
         v_uid = p_client
         or coalesce(public.is_owner(), false)
         or watch_internal.authorize_attempt(entry_id, 'finish')
       ) then
      perform public.append_watch_workout_log(p_client, p_entry);
      return;
    end if;

    -- 3. Only after rollback. The client and owner can still save. The bound
    --    coach can save one finish for an unfinished attempt that rollback
    --    ended within the last 2 hours. A later rewrite is rejected.
    if not public.watch_sync_capability()
       and (
         v_uid = p_client
         or coalesce(public.is_owner(), false)
         or exists (
           select 1 from public.watch_attempts a
            where a.attempt_id = entry_id
              and a.client_id = p_client
              and a.session_coach_id = v_uid
              and a.status = 'ended'
              and a.finished_at is null
              and a.ended_at >= now() - interval '2 hours'
         )
       ) then
      v_updated := case when old_entry is not null
                        then public.merge_workout_log(old_entry, p_entry) || jsonb_build_object('watchShared', true)
                        else p_entry || jsonb_build_object('watchShared', true) end;
      if row_data is null then
        insert into watch_internal.tx_log_grants (txid, client_id, attempt_id)
        values (v_txid, p_client, entry_id) on conflict do nothing;
        insert into public.client_records (profile_id, data)
        values (p_client, jsonb_build_object('workoutLogs', jsonb_build_array(v_updated)));
        delete from watch_internal.tx_log_grants
         where txid = v_txid and client_id = p_client and attempt_id = entry_id;
        return;
      end if;
      if old_idx >= 0 then
        logs := jsonb_set(logs, array[old_idx::text], v_updated);
      else
        logs := logs || jsonb_build_array(v_updated);
      end if;
      insert into watch_internal.tx_log_grants (txid, client_id, attempt_id)
      values (v_txid, p_client, entry_id) on conflict do nothing;
      update public.client_records
         set data = jsonb_set(row_data, '{workoutLogs}', logs, true)
       where profile_id = p_client;
      delete from watch_internal.tx_log_grants
       where txid = v_txid and client_id = p_client and attempt_id = entry_id;
      if v_uid is distinct from p_client and not coalesce(public.is_owner(), false) then
        update public.watch_attempts
           set status = 'finished',
               finished_at = coalesce(finished_at, now()),
               updated_at = now()
         where attempt_id = entry_id
           and client_id = p_client
           and session_coach_id = v_uid
           and status = 'ended'
           and finished_at is null;
      end if;
      return;
    end if;

    raise exception 'Not allowed.';
  end if;

  if row_data is null then
    insert into public.client_records (profile_id, data)
    values (p_client, jsonb_build_object('workoutLogs', jsonb_build_array(p_entry)));
    return;
  end if;

  if old_idx >= 0 then
    logs := jsonb_set(logs, array[old_idx::text], p_entry);
  else
    logs := logs || jsonb_build_array(p_entry);
  end if;
  update public.client_records
     set data = jsonb_set(row_data, '{workoutLogs}', logs, true)
   where profile_id = p_client;
end;
$$;
revoke all on function public.append_workout_log(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.append_workout_log(uuid, jsonb) to authenticated, service_role;

-- 9c2. Explicit coach/owner comment on a finished workout (new app builds).
--      Patches ONLY coachComment + coachCommentAt; never touches sets, rounds, or top-level fields.
create or replace function public.watch_set_workout_comment(
  p_client uuid,
  p_log_id text,
  p_comment text,
  p_comment_at timestamptz default now()
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_txid text := pg_current_xact_id()::text;
  v_id text;
  row_data jsonb;
  logs jsonb;
  old_entry jsonb;
  old_idx int := -1;
  v_updated jsonb;
  i int;
begin
  if v_uid is null or p_client is null or coalesce(btrim(p_log_id), '') = '' then
    raise exception 'Not allowed.';
  end if;
  if v_uid = p_client
     or not (coalesce(public.is_owner(), false) or coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;

  v_id := watch_internal.resolve_attempt_id(btrim(p_log_id));
  select data into row_data from public.client_records where profile_id = p_client for update;
  if row_data is null then
    raise exception 'Workout not found.';
  end if;
  logs := coalesce(row_data->'workoutLogs', '[]'::jsonb);
  if jsonb_typeof(logs) <> 'array' then logs := '[]'::jsonb; end if;
  for i in 0 .. jsonb_array_length(logs) - 1 loop
    if logs->i->>'id' = v_id then
      old_entry := logs->i;
      old_idx := i;
      exit;
    end if;
  end loop;
  if old_idx < 0 then
    raise exception 'Workout not found.';
  end if;

  v_updated := old_entry || jsonb_build_object(
    'coachComment', to_jsonb(coalesce(p_comment, '')),
    'coachCommentAt', to_jsonb(coalesce(p_comment_at, now()))
  );
  logs := jsonb_set(logs, array[old_idx::text], v_updated);

  insert into watch_internal.tx_log_grants (txid, client_id, attempt_id)
  values (v_txid, p_client, v_id) on conflict do nothing;
  update public.client_records
     set data = jsonb_set(row_data, '{workoutLogs}', logs, true)
   where profile_id = p_client;
  delete from watch_internal.tx_log_grants
   where txid = v_txid and client_id = p_client and attempt_id = v_id;

  return v_updated;
end;
$$;
revoke all on function public.watch_set_workout_comment(uuid, text, text, timestamptz) from public, anon, authenticated;
grant execute on function public.watch_set_workout_comment(uuid, text, text, timestamptz) to authenticated, service_role;

-- 9d. Legacy end_live_logs, end_open_live_days & close_stale_live_days
create or replace function public.end_live_logs(p_client uuid, p_date date, p_day text default null::text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null
     or (v_uid is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;

  perform watch_internal.mark_explicit_end();

  if p_day is null then
    update public.live_day_runs r set ended_at = now()
     where r.client_id = p_client and r.log_date = p_date and r.ended_at is null
       and (v_uid = p_client or coalesce(public.is_owner(), false)
            or not watch_internal.live_run_has_open_watch(r.id)
            or (r.started_role = 'coach' and coalesce(r.trainer_id, r.started_by) = v_uid));
    update public.live_set_logs s set ended_at = now()
     where s.client_id = p_client and s.log_date = p_date and s.ended_at is null
       and (s.attempt_id is null or not watch_internal.attempt_is_watch(s.attempt_id)
            or v_uid = p_client or coalesce(public.is_owner(), false))
       and (s.exercise_name not in ('__day_started_coach__', '__day_started_client__')
            or not exists (
              select 1 from public.live_day_runs r
               where r.client_id = s.client_id and r.log_date = s.log_date and r.day_id = s.day_id and r.ended_at is null
            ));
    return;
  end if;

  update public.live_day_runs r set ended_at = now()
   where r.client_id = p_client and r.log_date = p_date and r.day_id = p_day and r.ended_at is null
     and (v_uid = p_client or coalesce(public.is_owner(), false)
          or not watch_internal.live_run_has_open_watch(r.id)
          or (r.started_role = 'coach' and coalesce(r.trainer_id, r.started_by) = v_uid));
  update public.live_set_logs s set ended_at = now()
   where s.client_id = p_client and s.log_date = p_date and s.day_id = p_day and s.ended_at is null
     and (s.attempt_id is null or not watch_internal.attempt_is_watch(s.attempt_id)
          or v_uid = p_client or coalesce(public.is_owner(), false))
     and (s.exercise_name not in ('__day_started_coach__', '__day_started_client__')
          or not exists (
            select 1 from public.live_day_runs r
             where r.client_id = s.client_id and r.log_date = s.log_date and r.day_id = s.day_id and r.ended_at is null
          ));
  perform watch_internal.clear_explicit_end();
end;
$$;
revoke all on function public.end_live_logs(uuid, date, text) from public, anon, authenticated;
grant execute on function public.end_live_logs(uuid, date, text) to authenticated, service_role;

create or replace function public.end_open_live_days(p_client uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null
     or (v_uid is distinct from p_client
         and not coalesce(public.is_owner(), false)
         and not coalesce(public.coach_works_with_client(p_client), false)) then
    raise exception 'Not allowed.';
  end if;

  perform watch_internal.mark_explicit_end();

  update public.live_day_runs r set ended_at = now()
   where r.client_id = p_client and r.ended_at is null
     and (v_uid = p_client or coalesce(public.is_owner(), false)
          or not watch_internal.live_run_has_open_watch(r.id)
          or (r.started_role = 'coach' and coalesce(r.trainer_id, r.started_by) = v_uid));

  -- Only close day-start markers for days whose live_day_runs were actually closed (P2-3)
  update public.live_set_logs s set ended_at = now()
   where s.client_id = p_client and s.ended_at is null
     and s.exercise_name in ('__day_started_coach__', '__day_started_client__')
     and not exists (
       select 1 from public.live_day_runs r
        where r.client_id = s.client_id and r.log_date = s.log_date and r.day_id = s.day_id and r.ended_at is null
     );

  perform watch_internal.clear_explicit_end();
end;
$$;
revoke all on function public.end_open_live_days(uuid) from public, anon, authenticated;
grant execute on function public.end_open_live_days(uuid) to authenticated, service_role;

create or replace function public.close_stale_live_days(p_idle interval default '03:00:00'::interval)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  closed integer;
begin
  perform watch_internal.mark_explicit_end();
  update public.live_day_runs r
     set ended_at = now()
   where r.ended_at is null
     and r.started_at < now() - p_idle
     and not exists (
       select 1 from public.live_set_logs s
        where s.client_id = r.client_id and s.log_date = r.log_date and s.day_id = r.day_id
          and s.updated_at >= now() - p_idle
     );
  get diagnostics closed = row_count;

  update public.live_set_logs s
     set ended_at = now()
   where s.ended_at is null
     and s.exercise_name in ('__day_started_coach__', '__day_started_client__')
     and (
       not exists (
         select 1 from public.live_day_runs r
          where r.client_id = s.client_id and r.log_date = s.log_date and r.day_id = s.day_id and r.ended_at is null
       )
       or s.updated_at < now() - p_idle
     );

  -- Also close stale open Watch attempts so abandoned morning workouts never linger
  update public.watch_attempts
     set status = 'ended', ended_at = coalesce(ended_at, expires_at), updated_at = now()
   where status = 'open' and (expires_at <= now() or last_activity_at < now() - p_idle);

  perform watch_internal.clear_explicit_end();
  return closed;
end;
$$;
revoke all on function public.close_stale_live_days(interval) from public, anon, authenticated;
grant execute on function public.close_stale_live_days(interval) to service_role;


-- Close other days' live runs, except a run that still has an open watch
-- attempt. Returns the days that stayed open so the app does not treat them
-- as closed.
create or replace function public.watch_close_other_days(
  p_client uuid,
  p_keep_day text,
  p_keep_date date default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := now();
  v_kept jsonb := '[]'::jsonb;
  v_closed jsonb := '[]'::jsonb;
  r public.live_day_runs%rowtype;
begin
  if v_uid is null or p_client is null or coalesce(btrim(p_keep_day), '') = '' then
    raise exception 'Not allowed.';
  end if;
  perform watch_internal.mark_explicit_end();
  if v_uid is distinct from p_client
     and not coalesce(public.is_owner(), false)
     and not coalesce(public.coach_works_with_client(p_client), false) then
    raise exception 'Not allowed.';
  end if;

  for r in
    select * from public.live_day_runs
     where client_id = p_client
       and ended_at is null
       and (day_id is distinct from p_keep_day or (p_keep_date is not null and log_date is distinct from p_keep_date))
     for update
  loop
    if watch_internal.live_run_has_open_watch(r.id) then
      v_kept := v_kept || jsonb_build_array(jsonb_build_object('day_id', r.day_id, 'log_date', r.log_date));
    else
      update public.live_day_runs set ended_at = v_now where id = r.id and ended_at is null;
      v_closed := v_closed || jsonb_build_array(jsonb_build_object('day_id', r.day_id, 'log_date', r.log_date));
    end if;
  end loop;

  update public.live_set_logs s
     set ended_at = v_now
   where s.client_id = p_client
     and s.ended_at is null
     and s.exercise_name in ('__day_started_coach__', '__day_started_client__')
     and (s.day_id is distinct from p_keep_day or (p_keep_date is not null and s.log_date is distinct from p_keep_date))
     and not exists (
       select 1 from public.live_day_runs run
        where run.client_id = s.client_id and run.log_date = s.log_date and run.day_id = s.day_id
          and run.ended_at is null
     );

  perform watch_internal.clear_explicit_end();
  return jsonb_build_object('kept', v_kept, 'closed', v_closed);
end;
$$;
revoke all on function public.watch_close_other_days(uuid, text, date) from public, anon, authenticated;
grant execute on function public.watch_close_other_days(uuid, text, date) to authenticated, service_role;

commit;
