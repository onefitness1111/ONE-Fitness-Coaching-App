-- Session alerts, package end at 0, and the remaining-sessions audit.
--
-- Do not apply this to the live database until the owner says so.
-- Deploy session-low-alerts first. This file starts the hourly timer that
-- calls it. Until that function is deployed the timer has nowhere to send.
--
-- Built on the live definitions as of 30 Dec 2026. This file does not
-- replace client_plan_allowance, sessions_consumed, or
-- enrollment_session_allowance. Booking limits, billing periods, and
-- calendar expiry keep the bodies already on the live database.
--
-- Counts and ends one purchase at a time (entryId, or plan + start date
-- when an older row has no id), using the same booking attribution as the
-- app: a booking already stored on an entry stays there; otherwise the
-- primary entry if it still has room; otherwise the oldest entry with room.
--
-- An empty package still ends after 48 hours, or 48 hours after its last
-- booked session, even when the client holds another purchase. Adding
-- sessions back to that same entry cancels the end. A processing bank
-- payment is read from plan_payment_grants, not from a key on the entry.
--
-- Memberships are never ended. Nothing here calls Stripe, cancels a
-- booking, or queues an EnrichFit email. Never reads primary_trainer_id.
--
-- Safe to run more than once. Nothing is dropped.

alter table public.client_notices add column if not exists cycle_key text;
alter table public.client_notices add column if not exists entry_key text not null default '';

create table if not exists public.session_feature_flags (
  id boolean primary key default true check (id),
  primary_switch_enabled boolean not null default false,
  session_low_alerts_enabled boolean not null default false,
  alerts_enabled_at timestamptz,
  alerts_first_run_done boolean not null default false
);
insert into public.session_feature_flags (id) values (true) on conflict (id) do nothing;
alter table public.session_feature_flags enable row level security;
revoke all on table public.session_feature_flags from public, anon, authenticated;
grant select on table public.session_feature_flags to authenticated;
grant all on table public.session_feature_flags to service_role;

create or replace function public.package_end_removal_is_on()
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select false;
$$;

revoke all on function public.package_end_removal_is_on() from public, anon, authenticated;
grant execute on function public.package_end_removal_is_on() to service_role;

create or replace function public.session_alert_outbox_claimed(
  p_client uuid, p_entry text, p_cycle text, p_threshold text
) returns boolean
language sql
stable
as $$
  select false;
$$;

create or replace function public.session_low_alerts_are_on()
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select coalesce((select session_low_alerts_enabled from public.session_feature_flags where id), false);
$$;

revoke all on function public.session_low_alerts_are_on() from public, anon, authenticated;
grant execute on function public.session_low_alerts_are_on() to service_role;

alter table public.client_notices drop constraint if exists client_notices_kind;
alter table public.client_notices
  add constraint client_notices_kind
  check (kind in (
    'package_discount',
    'package_full',
    'package_confirmed',
    'balance_due',
    'session_refund',
    'unmarked_36h',
    'package_used_up',
    'membership_used_up',
    'sessions_low'
  ));

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'client_notices_one') then
    alter table public.client_notices
      add constraint client_notices_one unique (client_id, kind, plan_id, enrollment_start);
  end if;
end $$;

create table if not exists public.plan_session_adjustments (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.profiles (id) on delete cascade,
  plan_id text not null,
  entry_key text,
  old_value integer,
  new_value integer,
  changed_by uuid references public.profiles (id) on delete set null,
  changed_at timestamptz not null default now(),
  note text
);

comment on table public.plan_session_adjustments is
  'Remaining sessions a staff member set on one client purchase. Owner read only.';

create index if not exists plan_session_adjustments_client_plan
  on public.plan_session_adjustments (client_id, plan_id, changed_at desc);

alter table public.plan_session_adjustments enable row level security;

revoke all on table public.plan_session_adjustments from public, anon, authenticated;
do $$ begin
  execute 'revoke maintain on table public.plan_session_adjustments from public, anon, authenticated';
exception when syntax_error or feature_not_supported then null;
end $$;
grant select on table public.plan_session_adjustments to authenticated;
grant all on table public.plan_session_adjustments to service_role;

drop policy if exists plan_session_adjustments_owner_select on public.plan_session_adjustments;
create policy plan_session_adjustments_owner_select
  on public.plan_session_adjustments
  for select
  to authenticated
  using (public.is_owner());

-- plan_id and enrollment_start stay so calendar expiry can cancel an open
-- end for the same purchase. The row is identified by entry_key.
create table if not exists public.package_end_schedules (
  client_id uuid not null references public.profiles (id) on delete cascade,
  entry_key text not null,
  plan_id text not null,
  enrollment_start date not null,
  ends_at timestamptz not null,
  ended_at timestamptz,
  cancelled_at timestamptz,
  suppress_until_restored boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (client_id, entry_key)
);

comment on table public.package_end_schedules is
  'When a used-up package leaves the active profile. Cancelled if sessions are added back to that same purchase.';

alter table public.package_end_schedules enable row level security;

revoke all on table public.package_end_schedules from public, anon, authenticated;
do $$ begin
  execute 'revoke maintain on table public.package_end_schedules from public, anon, authenticated';
exception when syntax_error or feature_not_supported then null;
end $$;
grant select on table public.package_end_schedules to authenticated;
grant all on table public.package_end_schedules to service_role;

drop policy if exists package_end_schedules_owner_select on public.package_end_schedules;
create policy package_end_schedules_owner_select
  on public.package_end_schedules
  for select
  to authenticated
  using (public.is_owner());

create table if not exists public.session_alert_outbox (
  client_id uuid not null references public.profiles (id) on delete cascade,
  entry_key text not null,
  plan_id text not null,
  enrollment_start date not null,
  cycle_key text not null,
  threshold text not null,
  plan_kind text not null,
  plan_name text not null,
  remaining integer not null,
  renewal_label text,
  title text not null,
  body text not null,
  notify_client boolean not null default true,
  skip_client_email boolean not null default false,
  created_at timestamptz not null default now(),
  processed_at timestamptz,
  primary key (client_id, entry_key, cycle_key, threshold),
  constraint session_alert_outbox_threshold check (threshold in ('2', '0')),
  constraint session_alert_outbox_kind check (plan_kind in ('package', 'membership'))
);

comment on table public.session_alert_outbox is
  'Session alerts waiting to be sent. Marked sent only after a successful send.';

create index if not exists session_alert_outbox_unsent
  on public.session_alert_outbox (created_at)
  where processed_at is null;

alter table public.session_alert_outbox enable row level security;

revoke all on table public.session_alert_outbox from public, anon, authenticated;
do $$ begin
  execute 'revoke maintain on table public.session_alert_outbox from public, anon, authenticated';
exception when syntax_error or feature_not_supported then null;
end $$;
grant all on table public.session_alert_outbox to service_role;

-- Easy to change: set this to false to send the extra 1-2 left package
-- email even when that purchase already received a renewal reminder.
create or replace function public.session_alert_skip_repeat_low_email()
returns boolean
language sql
immutable
set search_path to 'public'
as $$
  select true;
$$;

revoke all on function public.session_alert_skip_repeat_low_email() from public, anon, authenticated;
grant execute on function public.session_alert_skip_repeat_low_email() to service_role;

create or replace function public.session_entry_key(p_entry jsonb, p_index integer)
returns text
language sql
immutable
set search_path to 'public'
as $$
  select public.package_entry_match_key(p_entry, p_index);
$$;

revoke all on function public.session_entry_key(jsonb, integer) from public, anon, authenticated;
grant execute on function public.session_entry_key(jsonb, integer) to service_role;

-- Plan-level remaining, using the live allowance and consumed functions.
-- Per-purchase checks use session_entry_counts instead.
create or replace function public.sessions_remaining(p_client uuid, p_plan text)
returns integer
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  allowance integer;
begin
  allowance := public.client_plan_allowance(p_client, p_plan);
  if allowance is null then
    return null;
  end if;
  return greatest(allowance - public.sessions_consumed(p_client, p_plan), 0);
end;
$$;

revoke all on function public.sessions_remaining(uuid, text) from public, anon, authenticated;
grant execute on function public.sessions_remaining(uuid, text) to service_role;

create or replace function public.membership_refill_label(
  p_anchor integer,
  p_start date,
  p_today date default null
) returns text
language plpgsql
stable
set search_path to 'public'
as $$
declare
  today date := coalesce(p_today, timezone('America/Los_Angeles', now())::date);
  day integer;
  y integer;
  m integer;
  target date;
begin
  day := p_anchor;
  if day is null or day < 1 then
    if p_start is not null then
      day := extract(day from p_start)::int;
    end if;
  end if;
  if day is null or day < 1 then
    target := (date_trunc('month', today) + interval '1 month')::date;
    return to_char(target, 'FMMonth FMDD, YYYY');
  end if;
  if day > 28 then
    day := 28;
  end if;
  y := extract(year from today)::int;
  m := extract(month from today)::int;
  if extract(day from today)::int >= day then
    m := m + 1;
    if m > 12 then
      m := 1;
      y := y + 1;
    end if;
  end if;
  target := make_date(y, m, day);
  return to_char(target, 'FMMonth FMDD, YYYY');
end;
$$;

revoke all on function public.membership_refill_label(integer, date, date) from public, anon, authenticated;
grant execute on function public.membership_refill_label(integer, date, date) to service_role;

-- Mark one purchase ended. Matches entryId when present, otherwise plan
-- and start date. Other purchases stay.
create or replace function public.mark_enrollment_ended(
  p_plans jsonb,
  p_plan text,
  p_start date,
  p_entry_key text default null
) returns jsonb
language plpgsql
immutable
set search_path to 'public'
as $$
declare
  result jsonb := '[]'::jsonb;
  elem jsonb;
  i integer;
  n integer;
  stamp text := to_char(timezone('America/Los_Angeles', now()), 'YYYY-MM-DD"T"HH24:MI:SS');
  key text;
begin
  n := jsonb_array_length(coalesce(p_plans, '[]'::jsonb));
  for i in 0 .. n - 1 loop
    elem := p_plans -> i;
    key := public.session_entry_key(elem, i);
    if coalesce(elem->>'status', '') = 'active'
       and (
         (p_entry_key is not null and key = p_entry_key)
         or (
           p_entry_key is null
           and elem->>'planId' = p_plan
           and left(coalesce(elem->>'startDate', ''), 10) = to_char(p_start, 'YYYY-MM-DD')
         )
       ) then
      elem := (elem - 'primary') || jsonb_build_object('status', 'ended', 'endedAt', stamp, 'primary', false);
    end if;
    result := result || jsonb_build_array(elem);
  end loop;
  return result;
end;
$$;

revoke all on function public.mark_enrollment_ended(jsonb, text, date, text) from public, anon, authenticated;
grant execute on function public.mark_enrollment_ended(jsonb, text, date, text) to service_role;

-- Keep the 3-argument name working for any caller that still uses it.
create or replace function public.mark_enrollment_ended(p_plans jsonb, p_plan text, p_start date)
returns jsonb
language sql
immutable
set search_path to 'public'
as $$
  select public.mark_enrollment_ended(p_plans, p_plan, p_start, null);
$$;

revoke all on function public.mark_enrollment_ended(jsonb, text, date) from public, anon, authenticated;
grant execute on function public.mark_enrollment_ended(jsonb, text, date) to service_role;

create or replace function public.session_alert_coach_ids(p_client uuid)
returns setof uuid
language plpgsql
stable
security definer
set search_path to 'public'
as $$
begin
  if exists (
    select 1
    from public.bookings b
    where b.client_id = p_client
      and b.trainer_id is not null
      and b.cancelled_at is null
      and coalesce(b.attendance_status, '') not in ('early-cancel', 'late-cancel')
      and (b.date::timestamp + make_interval(mins => coalesce(b.slot_min, 0)))
            at time zone 'America/Los_Angeles' > now()
  ) then
    return query
    select distinct b.trainer_id
    from public.bookings b
    where b.client_id = p_client
      and b.trainer_id is not null
      and b.cancelled_at is null
      and coalesce(b.attendance_status, '') not in ('early-cancel', 'late-cancel')
      and (b.date::timestamp + make_interval(mins => coalesce(b.slot_min, 0)))
            at time zone 'America/Los_Angeles' > now();
    return;
  end if;

  return query
  select b.trainer_id
  from public.bookings b
  where b.client_id = p_client
    and b.trainer_id is not null
    and b.cancelled_at is null
    and coalesce(b.attendance_status, '') not in ('early-cancel', 'late-cancel')
  order by b.date desc, b.slot_min desc
  limit 1;
end;
$$;

revoke all on function public.session_alert_coach_ids(uuid) from public, anon, authenticated;
grant execute on function public.session_alert_coach_ids(uuid) to service_role;

-- One row per active package or membership, with sessions used on that
-- purchase. Same attribution as the app.
create or replace function public.session_entry_counts(p_client uuid)
returns table (
  entry_key text,
  plan_id text,
  enrollment_start date,
  plan_kind text,
  plan_name text,
  entry jsonb,
  entry_index integer,
  is_primary boolean,
  allowance integer,
  used integer,
  occupying integer,
  sessions_left integer
)
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  plans jsonb;
  slot text;
  legacy integer;
  legacy_month text;
  anchor integer;
  unpaid boolean := false;
  today date := timezone('America/Los_Angeles', now())::date;
  n integer;
  i integer;
  elem jsonb;
  plan jsonb;
  kind text;
  key text;
  rows jsonb := '[]'::jsonb;
  primary_key text;
  marked integer := 0;
  slot_hits integer := 0;
  booking record;
  chosen text;
  claimed jsonb := '{}'::jsonb;
  used_map jsonb := '{}'::jsonb;
  occ_map jsonb := '{}'::jsonb;
  allow_map jsonb := '{}'::jsonb;
  bid text;
  candidate jsonb;
  oldest jsonb;
  started boolean;
  room boolean;
  allow_n integer;
  only_one boolean;
  w_key text;
  w_start date;
  w_end date;
  w_open boolean;
  in_window boolean;
  r jsonb;
begin
  select coalesce(c.plans, '[]'::jsonb), c.membership_plan_id,
         c.session_count_override, nullif(c.session_count_override_month, ''),
         c.billing_anchor_day, coalesce(c.has_outstanding_balance, false)
    into plans, slot, legacy, legacy_month, anchor, unpaid
  from public.clients c
  where c.profile_id = p_client;
  if plans is null or jsonb_typeof(plans) <> 'array' then
    return;
  end if;

  n := jsonb_array_length(plans);
  for i in 0 .. n - 1 loop
    elem := plans -> i;
    if coalesce(elem->>'status', '') <> 'active' then
      continue;
    end if;
    if coalesce(elem->>'startDate', '') !~ '^\d{4}-\d{2}-\d{2}' then
      continue;
    end if;
    select data into plan from public.membership_plans where id = elem->>'planId';
    kind := coalesce(plan->>'kind', '');
    if kind not in ('package', 'membership') then
      continue;
    end if;
    key := public.session_entry_key(elem, i);
    select count(*) = 1 into only_one
    from jsonb_array_elements(plans) e
    where e->>'planId' = elem->>'planId'
      and coalesce(e->>'status', '') = 'active';
    if kind = 'membership' then
      select b.period_key, b.period_start, b.period_end, b.open_ended
        into w_key, w_start, w_end, w_open
      from public.membership_billing_window(elem, anchor, today, unpaid) b;
    else
      w_key := to_char(today, 'YYYY-MM');
    end if;
    allow_n := public.enrollment_session_allowance(
      plan, elem, w_key, legacy, legacy_month,
      coalesce(only_one, false) and slot is not distinct from (elem->>'planId')
        and nullif(elem->>'maxSessionsOverride', '') is null
    );
    if kind = 'membership'
       and nullif(elem->>'heldFrom', '') is not null
       and nullif(elem->>'heldUntil', '') is not null
       and today < (elem->>'heldUntil')::date
       and today >= coalesce(nullif(elem->>'frozenFrom', '')::date, (elem->>'heldFrom')::date) then
      allow_n := greatest(coalesce(nullif(elem->>'heldSessions', '')::int, 0), 0);
    end if;
    rows := rows || jsonb_build_array(jsonb_build_object(
      'idx', i,
      'key', key,
      'planId', elem->>'planId',
      'kind', kind,
      'name', coalesce(nullif(plan->>'name', ''), case when kind = 'package' then 'package' else 'membership' end),
      'start', left(elem->>'startDate', 10),
      'primary', coalesce((elem->>'primary')::boolean, false),
      'entry', elem,
      'allowance', allow_n
    ));
    allow_map := allow_map || jsonb_build_object(key, allow_n);
    used_map := used_map || jsonb_build_object(key, 0);
    occ_map := occ_map || jsonb_build_object(key, 0);
    if coalesce((elem->>'primary')::boolean, false) then
      marked := marked + 1;
      if marked = 1 then
        primary_key := key;
      end if;
    end if;
    if slot is not null and elem->>'planId' = slot then
      slot_hits := slot_hits + 1;
    end if;
  end loop;

  if primary_key is null and slot_hits = 1 then
    select rowj->>'key' into primary_key
    from jsonb_array_elements(rows) rowj
    where rowj->>'planId' = slot
    limit 1;
  end if;
  if primary_key is null then
    select x.r->>'key' into primary_key
    from jsonb_array_elements(rows) as x(r)
    order by x.r->>'start', (x.r->>'idx')::int
    limit 1;
  end if;

  for candidate in select value from jsonb_array_elements(rows)
  loop
    if jsonb_typeof(candidate->'entry'->'bookedIds') = 'array' then
      for bid in select jsonb_array_elements_text(candidate->'entry'->'bookedIds')
      loop
        if bid <> '' and not (claimed ? bid) then
          claimed := claimed || jsonb_build_object(bid, candidate->>'key');
        end if;
      end loop;
    end if;
  end loop;

  for booking in
    select b.id::text as id, b.plan_id, b.date, b.slot_min, b.attendance_status
    from public.bookings b
    where b.client_id = p_client
      and b.cancelled_at is null
      and coalesce(b.is_physical_assessment, false) = false
      and coalesce(b.attendance_status, '') not in ('early-cancel', 'late-cancel')
      and b.plan_id is not null
      and b.plan_id not like 'single:%'
    order by b.date, b.slot_min, b.id
  loop
    -- Package ownership is the stored assignment. Do not reassign from
    -- whichever entry is primary right now.
    if exists (
      select 1 from public.membership_plans mp
      where mp.id = booking.plan_id and coalesce(mp.data->>'kind', '') = 'package'
    ) then
      chosen := null;
      if to_regclass('public.package_booking_entries') is not null then
        select a.entry_key into chosen
        from public.package_booking_entries a
        where a.booking_id = booking.id::uuid
          and a.client_id = p_client;
      end if;
      if chosen is not null and not (occ_map ? chosen) then
        select rowj->>'key' into chosen
        from public.package_booking_entries a
        cross join jsonb_array_elements(rows) as rowj
        where a.booking_id = booking.id::uuid
          and a.client_id = p_client
          and rowj->>'planId' = booking.plan_id
          and (
            (a.entry_id is not null and rowj->'entry'->>'entryId' = a.entry_id)
            or (
              a.entry_id is null
              and a.entry_start is not null
              and rowj->>'start' = a.entry_start::text
              and (
                select count(*) from jsonb_array_elements(rows) as other
                where other->>'planId' = booking.plan_id
                  and other->>'start' = a.entry_start::text
              ) = 1
            )
          )
        limit 1;
      end if;
      if chosen is null or not (occ_map ? chosen) then
        continue;
      end if;
      occ_map := jsonb_set(occ_map, array[chosen], to_jsonb(coalesce((occ_map ->> chosen)::int, 0) + 1));
      if booking.attendance_status in ('checked-in', 'no-show') then
        used_map := jsonb_set(used_map, array[chosen], to_jsonb(coalesce((used_map ->> chosen)::int, 0) + 1));
      end if;
      continue;
    end if;
    chosen := claimed ->> booking.id;
    if chosen is null then
      if exists (
        select 1 from jsonb_array_elements(rows) rowj
        where rowj->>'planId' = booking.plan_id and rowj->>'kind' = 'membership'
      ) then
        in_window := false;
        for candidate in
          select value from jsonb_array_elements(rows)
          where value->>'planId' = booking.plan_id and value->>'kind' = 'membership'
        loop
          select b.period_start, b.period_end, b.open_ended
            into w_start, w_end, w_open
          from public.membership_billing_window(candidate->'entry', anchor, today, unpaid) b;
          if (
            nullif(candidate->'entry'->>'heldUntil', '') is not null
            and today < (candidate->'entry'->>'heldUntil')::date
            and today >= coalesce(nullif(candidate->'entry'->>'frozenFrom', '')::date, nullif(candidate->'entry'->>'heldFrom', '')::date)
            and booking.date >= coalesce(nullif(candidate->'entry'->>'heldFrom', '')::date, booking.date)
            and booking.date < (candidate->'entry'->>'heldUntil')::date
          ) or (
            not (
              nullif(candidate->'entry'->>'heldUntil', '') is not null
              and today < (candidate->'entry'->>'heldUntil')::date
              and today >= coalesce(nullif(candidate->'entry'->>'frozenFrom', '')::date, nullif(candidate->'entry'->>'heldFrom', '')::date)
            )
            and public.membership_date_in_window(booking.date, w_start, w_end, w_open)
            and not (
              nullif(candidate->'entry'->>'heldUntil', '') is not null
              and booking.date >= coalesce(nullif(candidate->'entry'->>'frozenFrom', '')::date, nullif(candidate->'entry'->>'heldFrom', '')::date)
              and booking.date < (candidate->'entry'->>'heldUntil')::date
            )
          ) then
            in_window := true;
            exit;
          end if;
        end loop;
        if not in_window then
          continue;
        end if;
      end if;

      chosen := null;
      select value into candidate
      from jsonb_array_elements(rows)
      where value->>'key' = primary_key
        and value->>'planId' = booking.plan_id
      limit 1;
      if candidate is not null then
        started := coalesce(candidate->>'start', '') = '' or (candidate->>'start') <= booking.date::text;
        allow_n := nullif(candidate->>'allowance', '')::int;
        room := allow_n is null or coalesce((occ_map ->> (candidate->>'key'))::int, 0) < allow_n;
        if started and room then
          chosen := candidate->>'key';
        end if;
      end if;

      if chosen is null then
        for oldest in
          select value
          from jsonb_array_elements(rows)
          where value->>'planId' = booking.plan_id
            and (coalesce(value->>'start', '') = '' or (value->>'start') <= booking.date::text)
          order by value->>'start', (value->>'idx')::int
        loop
          allow_n := nullif(oldest->>'allowance', '')::int;
          room := allow_n is null or coalesce((occ_map ->> (oldest->>'key'))::int, 0) < allow_n;
          if room then
            chosen := oldest->>'key';
            exit;
          end if;
        end loop;
      end if;

      if chosen is null then
        select value->>'key' into chosen
        from jsonb_array_elements(rows)
        where value->>'planId' = booking.plan_id
        order by case when value->>'key' = primary_key then 0 else 1 end, value->>'start', (value->>'idx')::int
        limit 1;
      end if;
    end if;

    if chosen is null or not (occ_map ? chosen) then
      continue;
    end if;
    occ_map := jsonb_set(occ_map, array[chosen], to_jsonb(coalesce((occ_map ->> chosen)::int, 0) + 1));
    if booking.attendance_status in ('checked-in', 'no-show') then
      used_map := jsonb_set(used_map, array[chosen], to_jsonb(coalesce((used_map ->> chosen)::int, 0) + 1));
    end if;
  end loop;

  for r in select value from jsonb_array_elements(rows)
  loop
    entry_key := r->>'key';
    plan_id := r->>'planId';
    enrollment_start := (r->>'start')::date;
    plan_kind := r->>'kind';
    plan_name := r->>'name';
    entry := r->'entry';
    entry_index := (r->>'idx')::int;
    is_primary := (r->>'key') = primary_key;
    allowance := nullif(r->>'allowance', '')::int;
    used := coalesce((used_map ->> (r->>'key'))::int, 0);
    occupying := coalesce((occ_map ->> (r->>'key'))::int, 0);
    sessions_left := case
      when allowance is null then null
      else greatest(allowance - used, 0)
    end;
    return next;
  end loop;
end;
$$;

revoke all on function public.session_entry_counts(uuid) from public, anon, authenticated;
grant execute on function public.session_entry_counts(uuid) to service_role;

create or replace function public.session_entry_bank_processing(p_client uuid, p_entry jsonb)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1
    from public.plan_payment_grants g
    where g.profile_id = p_client
      and g.status = 'processing'
      and (
        (nullif(p_entry->>'paymentIntentId', '') is not null and g.payment_intent_id = p_entry->>'paymentIntentId')
        or (
          nullif(p_entry->>'paymentIntentId', '') is null
          and g.plan_id = p_entry->>'planId'
        )
      )
  );
$$;

revoke all on function public.session_entry_bank_processing(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.session_entry_bank_processing(uuid, jsonb) to service_role;

drop function if exists public.client_has_other_sessions(uuid, text);
create function public.client_has_other_sessions(p_client uuid, p_entry_key text)
returns boolean
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  today date := timezone('America/Los_Angeles', now())::date;
  paused boolean;
  rec record;
  start_on date;
begin
  select coalesce(membership_paused, false) into paused from public.clients where profile_id = p_client;
  for rec in select * from public.session_entry_counts(p_client) loop
    if rec.entry_key is not distinct from p_entry_key then
      continue;
    end if;
    if coalesce(rec.entry->>'status', '') is distinct from 'active' then
      continue;
    end if;
    if coalesce(rec.entry->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then
      start_on := left(rec.entry->>'startDate', 10)::date;
      if start_on > today then
        continue;
      end if;
    end if;
    if rec.entry->>'endsAt' is not null and left(rec.entry->>'endsAt', 10) < to_char(today, 'YYYY-MM-DD') then
      continue;
    end if;
    if nullif(rec.entry->>'heldUntil', '') is not null
       and today < (rec.entry->>'heldUntil')::date
       and today >= coalesce(nullif(rec.entry->>'frozenFrom', '')::date, nullif(rec.entry->>'heldFrom', '')::date, today) then
      continue;
    end if;
    if rec.sessions_left is not null and rec.sessions_left <= 0 then
      continue;
    end if;
    if public.session_entry_bank_processing(p_client, rec.entry) then
      continue;
    end if;
    if rec.plan_kind = 'membership' and paused and rec.is_primary then
      continue;
    end if;
    return true;
  end loop;
  return false;
end;
$$;

revoke all on function public.client_has_other_sessions(uuid, text) from public, anon, authenticated;
grant execute on function public.client_has_other_sessions(uuid, text) to service_role;

-- After a used-up package ends, keep membership_plan_id on a plan the
-- client still holds. Prefer sync_primary_membership when that function
-- is already in the database. Otherwise promote the newest active entry
-- that still has sessions, matching cancelMembershipEntry.
create or replace function public.promote_after_package_end(p_client uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  plans jsonb;
  slot text;
  next jsonb := '[]'::jsonb;
  elem jsonb;
  i integer;
  n integer;
  winner integer := -1;
  winner_start text := '';
  left_n integer;
  key text;
  has_sync boolean;
begin
  select c.plans, c.membership_plan_id into plans, slot
  from public.clients c
  where c.profile_id = p_client
  for update;
  if plans is null or jsonb_typeof(plans) <> 'array' then
    return;
  end if;

  select exists (
    select 1 from pg_proc p
    join pg_namespace ns on ns.oid = p.pronamespace
    where ns.nspname = 'public' and p.proname = 'sync_primary_membership'
  ) into has_sync;

  if has_sync then
    execute 'select public.sync_primary_membership($1)' using p_client;
    -- If the switch left the slot empty while another active plan remains,
    -- point the slot at a held plan so the merit badge stays.
    select c.plans, c.membership_plan_id into plans, slot
    from public.clients c where c.profile_id = p_client;
  end if;

  n := jsonb_array_length(plans);
  if slot is not null and exists (
    select 1 from jsonb_array_elements(plans) e
    where coalesce(e->>'status', '') = 'active' and e->>'planId' = slot
  ) then
    return;
  end if;

  for i in 0 .. n - 1 loop
    elem := plans -> i;
    if coalesce(elem->>'status', '') <> 'active' then
      continue;
    end if;
    key := public.session_entry_key(elem, i);
    select c.sessions_left into left_n
    from public.session_entry_counts(p_client) c
    where c.entry_key = key;
    if left_n is null or left_n > 0 then
      if winner < 0 or coalesce(elem->>'startDate', '') > winner_start then
        winner := i;
        winner_start := coalesce(elem->>'startDate', '');
      end if;
    end if;
  end loop;

  if winner < 0 then
    for i in 0 .. n - 1 loop
      elem := plans -> i;
      if coalesce(elem->>'status', '') = 'active'
         and coalesce(elem->>'planId', '') <> '' then
        if winner < 0 or coalesce(elem->>'startDate', '') > winner_start then
          winner := i;
          winner_start := coalesce(elem->>'startDate', '');
        end if;
      end if;
    end loop;
  end if;

  if winner < 0 then
    if slot is not null then
      update public.clients set membership_plan_id = null where profile_id = p_client;
    end if;
    return;
  end if;

  for i in 0 .. n - 1 loop
    elem := plans -> i;
    if i = winner then
      elem := elem || jsonb_build_object('primary', true);
    elsif coalesce((elem->>'primary')::boolean, false) then
      elem := elem - 'primary';
    end if;
    next := next || jsonb_build_array(elem);
  end loop;

  update public.clients
     set plans = next,
         membership_plan_id = case
           when nullif(btrim(coalesce(stripe_subscription_id, '')), '') is null
             then next -> winner ->> 'planId'
           else membership_plan_id
         end
   where profile_id = p_client;
end;
$$;

revoke all on function public.promote_after_package_end(uuid) from public, anon, authenticated;
grant execute on function public.promote_after_package_end(uuid) to service_role;

create or replace function public.refresh_client_session_state(p_client uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  paused boolean;
  anchor integer;
  today date := timezone('America/Los_Angeles', now())::date;
  rec record;
  left_n integer;
  cycle text;
  want text;
  renewal_label text;
  vtitle text;
  vbody text;
  notice_kind text;
  last_future timestamptz;
  computed timestamptz;
  existing public.package_end_schedules%rowtype;
  hf date;
  hu date;
  skip_alert boolean;
  hide_client boolean;
  skip_email boolean;
  start_on date;
begin
  if not public.session_low_alerts_are_on()
     and not (
       to_regprocedure('public.package_end_removal_is_on()') is not null
       and public.package_end_removal_is_on()
     ) then
    return;
  end if;
  if to_regprocedure('public.repair_package_booking_entries()') is not null then
    perform public.repair_package_booking_entries();
  end if;

  select coalesce(c.membership_paused, false), c.billing_anchor_day
    into paused, anchor
  from public.clients c
  where c.profile_id = p_client;
  if not found then
    return;
  end if;

  for rec in select * from public.session_entry_counts(p_client)
  loop
    start_on := rec.enrollment_start;
    left_n := rec.sessions_left;

    if rec.plan_kind = 'package' and public.session_entry_bank_processing(p_client, rec.entry) then
      update public.package_end_schedules
         set cancelled_at = now()
       where client_id = p_client and entry_key = rec.entry_key
         and ended_at is null and cancelled_at is null;
      delete from public.session_alert_outbox
       where client_id = p_client and entry_key = rec.entry_key
         and processed_at is null;
      continue;
    end if;

    if rec.plan_kind = 'package' and public.package_end_removal_is_on() then
      if left_n is not null and left_n = 0 then
        select max((b.date::timestamp + make_interval(mins => coalesce(b.slot_min, 0))) at time zone 'America/Los_Angeles')
          into last_future
        from public.bookings b
        where b.client_id = p_client
          and b.plan_id = rec.plan_id
          and b.cancelled_at is null
          and coalesce(b.is_physical_assessment, false) = false
          and coalesce(b.attendance_status, '') not in ('early-cancel', 'late-cancel')
          and (b.date::timestamp + make_interval(mins => coalesce(b.slot_min, 0))) at time zone 'America/Los_Angeles' > now()
          and (
            (
              to_regclass('public.package_booking_entries') is not null
              and exists (
                select 1 from public.package_booking_entries a
                where a.booking_id = b.id
                  and a.client_id = p_client
                  and a.entry_key = rec.entry_key
              )
            )
            or (
              to_regclass('public.package_booking_entries') is null
              and (
                (
                  jsonb_typeof(rec.entry->'bookedIds') = 'array'
                  and jsonb_array_length(rec.entry->'bookedIds') > 0
                  and rec.entry->'bookedIds' ? b.id::text
                )
                or (
                  (rec.entry->'bookedIds' is null
                    or jsonb_typeof(rec.entry->'bookedIds') <> 'array'
                    or jsonb_array_length(rec.entry->'bookedIds') = 0)
                  and not exists (
                    select 1 from public.session_entry_counts(p_client) other
                    where other.plan_id = rec.plan_id and other.entry_key <> rec.entry_key
                  )
                )
              )
            )
          );

        select * into existing
        from public.package_end_schedules
        where client_id = p_client and entry_key = rec.entry_key;

        if not found or existing.ended_at is not null then
          if not found then
            computed := now() + interval '48 hours';
            if last_future is not null and last_future + interval '48 hours' > computed then
              computed := last_future + interval '48 hours';
            end if;
            insert into public.package_end_schedules (client_id, entry_key, plan_id, enrollment_start, ends_at)
            values (p_client, rec.entry_key, rec.plan_id, start_on, computed)
            on conflict (client_id, entry_key) do nothing;
          end if;
        elsif existing.cancelled_at is not null then
          computed := now() + interval '48 hours';
          if last_future is not null and last_future + interval '48 hours' > computed then
            computed := last_future + interval '48 hours';
          end if;
          update public.package_end_schedules
             set ends_at = computed, cancelled_at = null, suppress_until_restored = false, created_at = now()
           where client_id = p_client and entry_key = rec.entry_key
             and ended_at is null;
        else
          computed := existing.created_at + interval '48 hours';
          if last_future is not null and last_future + interval '48 hours' > computed then
            computed := last_future + interval '48 hours';
          end if;
          if computed is distinct from existing.ends_at then
            update public.package_end_schedules
               set ends_at = computed
             where client_id = p_client and entry_key = rec.entry_key
               and ended_at is null and cancelled_at is null;
          end if;
        end if;
      else
        update public.package_end_schedules
           set cancelled_at = coalesce(cancelled_at, now()), suppress_until_restored = false
         where client_id = p_client and entry_key = rec.entry_key
           and ended_at is null
           and (cancelled_at is null or suppress_until_restored);
      end if;
    end if;

    if not public.session_low_alerts_are_on() then
      continue;
    end if;

    skip_alert := false;
    if rec.plan_kind = 'membership' then
      hf := null;
      hu := null;
      select h.held_from, h.held_until into hf, hu
      from public.client_plan_hold(p_client, rec.plan_id) h;
      if paused and rec.is_primary then
        skip_alert := true;
      elsif hf is not null and today >= hf and today < hu then
        skip_alert := true;
      end if;
    end if;

    if left_n is null or left_n > 2 then
      want := null;
    elsif left_n = 0 then
      want := '0';
    else
      want := '2';
    end if;

    hide_client := public.client_has_other_sessions(p_client, rec.entry_key);
    skip_email := false;
    -- Repeat low-session email is skipped only on the first scan after
    -- alerts are turned on. A later run sends the email even if a renewal
    -- notice already exists.
    if want = '2' and rec.plan_kind = 'package'
       and public.session_alert_skip_repeat_low_email()
       and not coalesce((select alerts_first_run_done from public.session_feature_flags where id), false) then
      skip_email := exists (
        select 1 from public.client_notices n
        where n.client_id = p_client
          and n.plan_id = rec.plan_id
          and n.enrollment_start = start_on
          and (n.entry_key = '' or n.entry_key = rec.entry_key)
          and n.kind in ('package_full', 'package_discount')
      );
    end if;

    if rec.plan_kind = 'package' then
      cycle := to_char(start_on, 'YYYY-MM-DD') || ':' || rec.entry_key;
    else
      cycle := coalesce(
        (select b.period_key from public.membership_billing_window(rec.entry, anchor, today, false) b),
        to_char(today, 'YYYY-MM')
      );
    end if;

    if skip_alert or want is null then
      delete from public.session_alert_outbox o
       where o.client_id = p_client and o.entry_key = rec.entry_key
         and o.processed_at is null
         and (
           to_regprocedure('public.session_alert_outbox_claimed(uuid,text,text,text)') is null
           or not public.session_alert_outbox_claimed(o.client_id, o.entry_key, o.cycle_key, o.threshold)
         );
    else
      delete from public.session_alert_outbox o
       where o.client_id = p_client and o.entry_key = rec.entry_key
         and o.processed_at is null
         and (
           to_regprocedure('public.session_alert_outbox_claimed(uuid,text,text,text)') is null
           or not public.session_alert_outbox_claimed(o.client_id, o.entry_key, o.cycle_key, o.threshold)
         );
      renewal_label := case
        when rec.plan_kind = 'membership' then public.membership_refill_label(anchor, start_on, today)
        else null
      end;
      if want = '0' and rec.plan_kind = 'package' then
        vtitle := 'Sessions used up';
        vbody := format('Your %s is used up. Renew now to keep booking.', rec.plan_name);
      elsif want = '0' then
        vtitle := 'Sessions used up';
        vbody := format('You''ve used all your sessions this cycle. They refill on %s.', coalesce(renewal_label, 'your next renewal'));
      elsif rec.plan_kind = 'membership' then
        vtitle := 'Sessions running low';
        vbody := format('You have %s session%s left on %s this cycle.', left_n, case when left_n = 1 then '' else 's' end, rec.plan_name);
      else
        vtitle := 'Sessions running low';
        vbody := format('Your %s has %s session%s left. Renew now to keep your sessions going.', rec.plan_name, left_n, case when left_n = 1 then '' else 's' end);
      end if;
      insert into public.session_alert_outbox (
        client_id, entry_key, plan_id, enrollment_start, cycle_key, threshold, plan_kind,
        plan_name, remaining, renewal_label, title, body, notify_client, skip_client_email
      ) values (
        p_client, rec.entry_key, rec.plan_id, start_on, cycle, want, rec.plan_kind,
        rec.plan_name, left_n, renewal_label, vtitle, vbody, not hide_client, skip_email or hide_client
      )
      on conflict (client_id, entry_key, cycle_key, threshold) do nothing;
    end if;

    -- Home cards and Buy again stay off when another purchase still has sessions.
    if hide_client then
      notice_kind := null;
    elsif want = '0' and rec.plan_kind = 'package' and not skip_alert then
      notice_kind := 'package_used_up';
    elsif want = '0' and rec.plan_kind = 'membership' and not skip_alert then
      notice_kind := 'membership_used_up';
    elsif want = '2' and rec.plan_kind = 'membership' and not skip_alert then
      notice_kind := 'sessions_low';
    else
      notice_kind := null;
    end if;

    if notice_kind is not null then
      insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body, cycle_key)
      values (p_client, notice_kind, rec.plan_id, start_on, rec.entry_key, vtitle, vbody, cycle)
      on conflict (client_id, kind, plan_id, enrollment_start, entry_key) do update
        set title = excluded.title,
            body = excluded.body,
            cycle_key = excluded.cycle_key,
            dismissed_at = case
              when public.client_notices.cycle_key is distinct from excluded.cycle_key then null
              else public.client_notices.dismissed_at
            end;
    end if;

    if hide_client or want is distinct from '0' or skip_alert then
      update public.client_notices
         set dismissed_at = now()
       where client_id = p_client and plan_id = rec.plan_id and enrollment_start = start_on
         and (entry_key = '' or entry_key = rec.entry_key)
         and kind in ('package_used_up', 'membership_used_up')
         and dismissed_at is null;
    end if;
    if hide_client or want is distinct from '2' or rec.plan_kind <> 'membership' or skip_alert then
      update public.client_notices
         set dismissed_at = now()
       where client_id = p_client and plan_id = rec.plan_id and enrollment_start = start_on
         and (entry_key = '' or entry_key = rec.entry_key)
         and kind = 'sessions_low'
         and dismissed_at is null;
    end if;
    if rec.plan_kind = 'package' and (hide_client or (want = '0' and not skip_alert)) then
      update public.client_notices
         set dismissed_at = now()
       where client_id = p_client and plan_id = rec.plan_id and enrollment_start = start_on
         and (entry_key = '' or entry_key = rec.entry_key)
         and kind in ('package_full', 'package_discount')
         and dismissed_at is null;
    end if;
  end loop;
end;
$$;

revoke all on function public.refresh_client_session_state(uuid) from public, anon, authenticated;
grant execute on function public.refresh_client_session_state(uuid) to service_role;

create or replace function public.apply_due_package_ends()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  s record;
  kind text;
  remaining integer;
  n integer := 0;
  next_plans jsonb;
  entry jsonb;
begin
  if to_regprocedure('public.package_end_removal_is_on()') is not null then
    if not public.package_end_removal_is_on() then
      return 0;
    end if;
  elsif not public.session_low_alerts_are_on() then
    return 0;
  end if;
  for s in
    select *
    from public.package_end_schedules
    where ended_at is null and cancelled_at is null and ends_at <= now()
  loop
    begin
      select coalesce(p.data->>'kind', '') into kind
      from public.membership_plans p where p.id = s.plan_id;
      if kind is distinct from 'package' then
        update public.package_end_schedules set cancelled_at = now()
         where client_id = s.client_id and entry_key = s.entry_key;
        continue;
      end if;

      select c.sessions_left, c.entry into remaining, entry
      from public.session_entry_counts(s.client_id) c
      where c.entry_key = s.entry_key;

      if entry is not null and public.session_entry_bank_processing(s.client_id, entry) then
        update public.package_end_schedules set cancelled_at = now()
         where client_id = s.client_id and entry_key = s.entry_key
           and ended_at is null;
        continue;
      end if;

      if remaining is null or remaining > 0 then
        update public.package_end_schedules set cancelled_at = now()
         where client_id = s.client_id and entry_key = s.entry_key
           and ended_at is null and cancelled_at is null;
        continue;
      end if;

      select c.plans into next_plans
      from public.clients c where c.profile_id = s.client_id;
      update public.clients
         set plans = public.mark_enrollment_ended(next_plans, s.plan_id, s.enrollment_start, s.entry_key)
       where profile_id = s.client_id;
      perform public.promote_after_package_end(s.client_id);
      update public.package_end_schedules
         set ended_at = now()
       where client_id = s.client_id and entry_key = s.entry_key
         and ended_at is null;
      update public.client_notices
         set dismissed_at = now()
       where client_id = s.client_id
         and plan_id = s.plan_id
         and enrollment_start = s.enrollment_start
         and client_notices.kind = 'package_used_up'
         and dismissed_at is null;
      n := n + 1;
    exception when others then
      raise warning 'package end skipped: %', sqlerrm;
    end;
  end loop;
  return n;
end;
$$;

revoke all on function public.apply_due_package_ends() from public, anon, authenticated;
grant execute on function public.apply_due_package_ends() to service_role;

create or replace function public.scan_session_alerts()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  ended integer;
begin
  if not public.session_low_alerts_are_on()
     and not (
       to_regprocedure('public.package_end_removal_is_on()') is not null
       and public.package_end_removal_is_on()
     ) then
    return 0;
  end if;
  if to_regprocedure('public.repair_package_booking_entries()') is not null then
    perform public.repair_package_booking_entries();
  end if;
  for r in select profile_id from public.clients loop
    begin
      perform public.refresh_client_session_state(r.profile_id);
    exception when others then
      raise warning 'session scan skipped one client';
    end;
  end loop;
  ended := public.apply_due_package_ends();
  update public.session_feature_flags
     set alerts_first_run_done = true
   where id and not alerts_first_run_done;
  return ended;
end;
$$;

revoke all on function public.scan_session_alerts() from public, anon, authenticated;
grant execute on function public.scan_session_alerts() to service_role;

create or replace function public.log_plan_session_adjustments(p_old public.clients, p_new public.clients)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  month text := to_char(timezone('America/Los_Angeles', now()), 'YYYY-MM');
  i integer;
  n integer;
  old_elem jsonb;
  new_elem jsonb;
  plan jsonb;
  old_allow integer;
  new_allow integer;
  consumed integer;
  key text;
begin
  if auth.uid() is null then
    return;
  end if;
  if p_old.plans is not distinct from p_new.plans
     and p_old.session_count_override is not distinct from p_new.session_count_override
     and p_old.session_count_override_month is not distinct from p_new.session_count_override_month then
    return;
  end if;

  n := greatest(jsonb_array_length(coalesce(p_old.plans, '[]'::jsonb)), jsonb_array_length(coalesce(p_new.plans, '[]'::jsonb)));
  for i in 0 .. n - 1 loop
    old_elem := p_old.plans -> i;
    new_elem := p_new.plans -> i;
    if old_elem->>'maxSessionsOverride' is not distinct from new_elem->>'maxSessionsOverride'
       and old_elem->>'maxSessionsOverrideMonth' is not distinct from new_elem->>'maxSessionsOverrideMonth' then
      continue;
    end if;
    select data into plan from public.membership_plans where id = coalesce(new_elem->>'planId', old_elem->>'planId');
    if plan is null or coalesce(plan->>'kind', '') not in ('package', 'membership') then
      continue;
    end if;
    old_allow := public.enrollment_session_allowance(
      plan, old_elem, month,
      p_old.session_count_override, p_old.session_count_override_month,
      p_old.membership_plan_id = old_elem->>'planId' and nullif(old_elem->>'maxSessionsOverride', '') is null
    );
    new_allow := public.enrollment_session_allowance(
      plan, new_elem, month,
      p_new.session_count_override, p_new.session_count_override_month,
      p_new.membership_plan_id = new_elem->>'planId' and nullif(new_elem->>'maxSessionsOverride', '') is null
    );
    if old_allow is not distinct from new_allow then
      continue;
    end if;
    key := public.session_entry_key(coalesce(new_elem, old_elem), i);
    select c.used into consumed
    from public.session_entry_counts(p_new.profile_id) c
    where c.entry_key = key;
    insert into public.plan_session_adjustments (client_id, plan_id, entry_key, old_value, new_value, changed_by, note)
    values (
      p_new.profile_id,
      coalesce(new_elem->>'planId', old_elem->>'planId'),
      key,
      case when old_allow is null then null else greatest(old_allow - coalesce(consumed, 0), 0) end,
      case when new_allow is null then null else greatest(new_allow - coalesce(consumed, 0), 0) end,
      auth.uid(),
      'Remaining sessions'
    );
  end loop;
end;
$$;

revoke all on function public.log_plan_session_adjustments(public.clients, public.clients) from public, anon, authenticated;

create or replace function public.trg_clients_session_state()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if not public.session_low_alerts_are_on() then
    return null;
  end if;
  begin
    perform public.log_plan_session_adjustments(old, new);
    perform public.refresh_client_session_state(new.profile_id);
  exception when others then
    raise warning 'session state skipped: %', sqlerrm;
  end;
  return null;
end;
$$;

revoke all on function public.trg_clients_session_state() from public, anon, authenticated;

drop trigger if exists trg_clients_session_state on public.clients;
create trigger trg_clients_session_state
  after update of plans, session_count_override, session_count_override_month
  on public.clients
  for each row
  execute function public.trg_clients_session_state();

create or replace function public.trg_bookings_session_state()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if not public.session_low_alerts_are_on() then
    return null;
  end if;
  begin
    if tg_op = 'DELETE' then
      perform public.refresh_client_session_state(old.client_id);
      return null;
    end if;
    perform public.refresh_client_session_state(new.client_id);
    if tg_op = 'UPDATE' and old.client_id is distinct from new.client_id then
      perform public.refresh_client_session_state(old.client_id);
    end if;
  exception when others then
    raise warning 'session refresh skipped: %', sqlerrm;
  end;
  return null;
end;
$$;

revoke all on function public.trg_bookings_session_state() from public, anon, authenticated;

drop trigger if exists trg_bookings_session_state on public.bookings;
create trigger trg_bookings_session_state
  after insert or delete or update of attendance_status, cancelled_at, plan_id, date, slot_min
  on public.bookings
  for each row
  execute function public.trg_bookings_session_state();

create or replace function public.package_end_label(p_client uuid, p_plan text)
returns text
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  at timestamptz;
begin
  if auth.uid() is null or not public.is_owner() then
    return null;
  end if;
  select s.ends_at into at
  from public.package_end_schedules s
  where s.client_id = p_client
    and s.plan_id = p_plan
    and s.ended_at is null
    and s.cancelled_at is null
  order by s.ends_at
  limit 1;
  if at is null then
    return null;
  end if;
  return to_char(at at time zone 'America/Los_Angeles', 'FMMonth FMDD, YYYY')
    || ' at '
    || to_char(at at time zone 'America/Los_Angeles', 'FMHH12:MI AM');
end;
$$;

revoke all on function public.package_end_label(uuid, text) from public, anon, authenticated;
grant execute on function public.package_end_label(uuid, text) to authenticated;

create or replace function public.latest_plan_session_adjustment(p_client uuid, p_plan text)
returns table (staff_name text, changed_label text)
language plpgsql
stable
security definer
set search_path to 'public'
as $$
begin
  if auth.uid() is null or not public.is_owner() then
    return;
  end if;
  return query
  select coalesce(nullif(btrim(p.name), ''), 'Staff')::text,
         (to_char(a.changed_at at time zone 'America/Los_Angeles', 'FMMonth FMDD, YYYY')
           || ' at '
           || to_char(a.changed_at at time zone 'America/Los_Angeles', 'FMHH12:MI AM'))::text
  from public.plan_session_adjustments a
  left join public.profiles p on p.id = a.changed_by
  where a.client_id = p_client and a.plan_id = p_plan
  order by a.changed_at desc
  limit 1;
end;
$$;

revoke all on function public.latest_plan_session_adjustment(uuid, text) from public, anon, authenticated;
grant execute on function public.latest_plan_session_adjustment(uuid, text) to authenticated;

drop function if exists public.dismiss_session_notice(text, date, text);

create or replace function public.dismiss_session_notice(
  p_plan text,
  p_start date,
  p_kind text,
  p_entry_key text default null
)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  me uuid := auth.uid();
  matches integer;
begin
  if me is null then
    raise exception 'Not signed in.';
  end if;
  if p_kind not in ('package_used_up', 'membership_used_up', 'sessions_low') then
    raise exception 'Unknown reminder.';
  end if;
  if nullif(p_entry_key, '') is null then
    select count(*) into matches
    from public.clients c
    cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
    where c.profile_id = me
      and e->>'planId' = p_plan
      and left(coalesce(e->>'startDate', ''), 10) = p_start::text;
    if matches <> 1 then
      raise exception 'Update the app to close this reminder.';
    end if;
  end if;
  update public.client_notices
     set dismissed_at = now()
   where client_id = me
     and plan_id = p_plan
     and enrollment_start = p_start
     and kind = p_kind
     and dismissed_at is null
     and (
       (nullif(p_entry_key, '') is not null and entry_key = p_entry_key)
       or (
         nullif(p_entry_key, '') is null
         and (
           entry_key = ''
           or (
             select count(*)
             from public.clients c
             cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
             where c.profile_id = me
               and e->>'planId' = p_plan
               and coalesce(e->>'status', '') = 'active'
               and left(coalesce(e->>'startDate', ''), 10) = p_start::text
           ) = 1
         )
       )
     );
  if not found then
    update public.client_notices
       set dismissed_at = coalesce(dismissed_at, now())
     where client_id = me
       and plan_id = p_plan
       and enrollment_start = p_start
       and kind = p_kind
       and (
         (nullif(p_entry_key, '') is not null and (entry_key = '' or entry_key = p_entry_key))
         or (
           nullif(p_entry_key, '') is null
           and (
             select count(*)
             from public.clients c
             cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
             where c.profile_id = me
               and e->>'planId' = p_plan
               and left(coalesce(e->>'startDate', ''), 10) = p_start::text
           ) = 1
         )
       );
  end if;
end;
$$;

revoke all on function public.dismiss_session_notice(text, date, text, text) from public, anon, authenticated;
grant execute on function public.dismiss_session_notice(text, date, text, text) to authenticated;

do $$
begin
  if exists (
       select 1 from information_schema.columns
       where table_schema = 'public' and table_name = 'email_templates' and column_name = 'key'
     )
     and exists (
       select 1 from information_schema.columns
       where table_schema = 'public' and table_name = 'email_templates' and column_name = 'trigger'
     ) then
    begin
      insert into public.email_templates (key, name, trigger, subject, body, enabled)
      select v.key, v.name, v.trigger, v.subject, v.body, true
      from (values
        ('sessions_low', 'Sessions running low', 'A client has 1 or 2 sessions left on a package',
          '{{sessions_left}} sessions left on {{plan_name}}',
          E'Hi {{client_first_name}},\n\n{{message}}\n'),
        ('sessions_low_membership', 'Membership sessions running low', 'A client has 1 or 2 sessions left on a membership this cycle',
          '{{sessions_left}} sessions left on {{plan_name}}',
          E'Hi {{client_first_name}},\n\n{{message}}\n'),
        ('package_used_up', 'Package used up', 'A client has used every session on a package',
          'Your {{plan_name}} is used up',
          E'Hi {{client_first_name}},\n\n{{message}}\n'),
        ('membership_used_up', 'Membership sessions used up', 'A client has used every session on a membership this cycle',
          'Your sessions refill on {{renewal_date}}',
          E'Hi {{client_first_name}},\n\n{{message}}\n')
      ) as v(key, name, trigger, subject, body)
      where not exists (select 1 from public.email_templates t where t.key = v.key);
    exception when others then
      raise notice 'session email templates were not added: %', sqlerrm;
    end;
  end if;
end $$;

-- The hourly call is scheduled by 20261231010000_package_purchase_identity.sql
-- only after session_feature_flags.functions_base_url is set for this database.
-- This file does not name a project URL.

create or replace function public.trg_session_feature_flags()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if new.session_low_alerts_enabled and not old.session_low_alerts_enabled then
    -- Turning alerts on later is a fresh day one. Drop anything queued
    -- while the feature was off, and allow the first-run email skip once.
    delete from public.session_alert_outbox where processed_at is null;
    new.alerts_enabled_at := now();
    new.alerts_first_run_done := false;
  elsif not new.session_low_alerts_enabled and old.session_low_alerts_enabled then
    delete from public.session_alert_outbox where processed_at is null;
  end if;
  return new;
end;
$$;

revoke all on function public.trg_session_feature_flags() from public, anon, authenticated;

drop trigger if exists trg_session_feature_flags on public.session_feature_flags;
create trigger trg_session_feature_flags
  before update of session_low_alerts_enabled
  on public.session_feature_flags
  for each row
  execute function public.trg_session_feature_flags();


alter table public.session_feature_flags
  add column if not exists package_end_removal_enabled boolean not null default false;
alter table public.session_feature_flags
  add column if not exists functions_base_url text;

create or replace function public.package_end_removal_is_on()
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select coalesce((select package_end_removal_enabled from public.session_feature_flags where id), false);
$$;
revoke all on function public.package_end_removal_is_on() from public, anon, authenticated;
grant execute on function public.package_end_removal_is_on() to service_role;

create table if not exists public.session_alert_deliveries (
  client_id uuid not null,
  entry_key text not null,
  cycle_key text not null,
  threshold text not null,
  channel text not null,
  recipient_id uuid not null,
  status text not null default 'claimed',
  claimed_at timestamptz not null default now(),
  sent_at timestamptz,
  last_error text,
  primary key (client_id, entry_key, cycle_key, threshold, channel, recipient_id),
  constraint session_alert_deliveries_status check (status in ('claimed', 'sent', 'retry'))
);
alter table public.session_alert_deliveries enable row level security;
revoke all on table public.session_alert_deliveries from public, anon, authenticated;
grant all on table public.session_alert_deliveries to service_role;

create or replace function public.claim_session_alert_delivery(
  p_client uuid, p_entry text, p_cycle text, p_threshold text, p_channel text, p_recipient uuid
) returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  claimed text;
begin
  insert into public.session_alert_deliveries (client_id, entry_key, cycle_key, threshold, channel, recipient_id, status)
  values (p_client, p_entry, p_cycle, p_threshold, p_channel, p_recipient, 'claimed')
  on conflict do nothing;
  if found then
    return true;
  end if;
  update public.session_alert_deliveries
     set status = 'claimed', claimed_at = now(), last_error = null
   where client_id = p_client and entry_key = p_entry and cycle_key = p_cycle
     and threshold = p_threshold and channel = p_channel and recipient_id = p_recipient
     and status = 'retry'
  returning status into claimed;
  return claimed is not null;
end;
$$;
revoke all on function public.claim_session_alert_delivery(uuid, text, text, text, text, uuid) from public, anon, authenticated;
grant execute on function public.claim_session_alert_delivery(uuid, text, text, text, text, uuid) to service_role;

create or replace function public.end_package_purchase(p_client uuid, p_key text)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_plans jsonb;
  idx integer;
  held jsonb;
  remaining integer;
  pending integer;
  kind text;
  stamp text := to_char(timezone('America/Los_Angeles', now()), 'YYYY-MM-DD"T"HH24:MI:SS');
begin
  if not public.package_end_removal_is_on() then
    return false;
  end if;
  select c.plans into v_plans from public.clients c where c.profile_id = p_client for update;
  idx := public.resolve_client_purchase_index(p_client, p_key);
  if idx is null then
    idx := public.resolve_purchase_index(v_plans, p_key);
  end if;
  if idx is null then
    return false;
  end if;
  held := v_plans -> idx;
  select coalesce(p.data->>'kind', '') into kind from public.membership_plans p where p.id = held->>'planId';
  if kind is distinct from 'package' or coalesce(held->>'status', '') is distinct from 'active' then
    return false;
  end if;
  if public.session_entry_bank_processing(p_client, held) then
    return false;
  end if;
  select c.sessions_left into remaining
  from public.session_entry_counts(p_client) c
  where c.entry_key = public.package_entry_match_key(held, idx);
  if remaining is null or remaining > 0 then
    return false;
  end if;
  select count(*) into pending
  from public.package_booking_entries a
  join public.bookings b on b.id = a.booking_id
  where a.client_id = p_client
    and (a.entry_key = public.package_entry_match_key(held, idx) or a.entry_key = p_key)
    and b.cancelled_at is null
    and coalesce(b.attendance_status, '') not in ('checked-in', 'no-show', 'early-cancel', 'late-cancel');
  if pending > 0 then
    return false;
  end if;
  perform public.patch_plan_entry(
    p_client,
    public.package_entry_match_key(held, idx),
    jsonb_build_object('status', 'ended', 'endedAt', stamp, 'primary', false),
    array['primary']
  );
  return true;
end;
$$;
revoke all on function public.end_package_purchase(uuid, text) from public, anon, authenticated;
grant execute on function public.end_package_purchase(uuid, text) to service_role;

create or replace function public.apply_due_package_ends()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  s record;
  n integer := 0;
begin
  if not public.package_end_removal_is_on() then
    return 0;
  end if;
  for s in
    select * from public.package_end_schedules
    where ended_at is null and cancelled_at is null and ends_at <= now()
  loop
    begin
      perform 1 from public.clients where profile_id = s.client_id for update;
      perform 1 from public.package_end_schedules
        where client_id = s.client_id and entry_key = s.entry_key
        for update;
      if public.end_package_purchase(s.client_id, s.entry_key) then
        perform public.promote_after_package_end(s.client_id);
        update public.package_end_schedules set ended_at = now()
         where client_id = s.client_id and entry_key = s.entry_key and ended_at is null;
        update public.client_notices set dismissed_at = now()
         where client_id = s.client_id and entry_key = s.entry_key
           and kind = 'package_used_up' and dismissed_at is null;
        n := n + 1;
      end if;
    exception when others then
      raise warning 'package end skipped: %', sqlerrm;
    end;
  end loop;
  return n;
end;
$$;

create or replace function public.promote_after_package_end(p_client uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_plans jsonb;
  slot text;
  slot_sub text;
  winner integer := -1;
  i integer;
  n integer;
  elem jsonb;
  next_plans jsonb := '[]'::jsonb;
  billed_plan text;
begin
  select c.plans, c.membership_plan_id, c.stripe_subscription_id
    into v_plans, slot, slot_sub
  from public.clients c where c.profile_id = p_client for update;
  if v_plans is null or jsonb_typeof(v_plans) <> 'array' then
    return;
  end if;
  n := jsonb_array_length(v_plans);
  -- Billing slot stays on the purchase that owns the live subscription.
  if slot_sub is not null then
    select billed->>'planId' into billed_plan
    from jsonb_array_elements(v_plans) billed
    where billed->>'subscriptionId' = slot_sub
      and coalesce(billed->>'status', '') = 'active'
    limit 1;
  end if;
  for i in 0 .. n - 1 loop
    elem := v_plans -> i;
    if coalesce(elem->>'status', '') = 'active' and winner < 0 then
      winner := i;
    end if;
  end loop;
  for i in 0 .. n - 1 loop
    elem := v_plans -> i;
    if i = winner then
      elem := elem || jsonb_build_object('primary', true);
    else
      elem := elem - 'primary';
    end if;
    next_plans := next_plans || jsonb_build_array(elem);
  end loop;
  update public.clients
     set plans = next_plans,
         membership_plan_id = coalesce(billed_plan, case when winner >= 0 then next_plans -> winner ->> 'planId' else null end),
         stripe_subscription_id = case
           when slot_sub is not null and billed_plan is null then null
           else stripe_subscription_id
         end,
         membership_cancels_at = case
           when slot_sub is not null and billed_plan is null then null
           when billed_plan is not null then membership_cancels_at
           else null
         end,
         pending_plan_id = case when billed_plan is not null then pending_plan_id else null end,
         stripe_schedule_id = case when billed_plan is not null then stripe_schedule_id else null end
   where profile_id = p_client;
end;
$$;

-- Schedule the alert worker only for this database's own functions URL.
create or replace function public.schedule_session_low_alerts()
returns text
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  existing bigint;
  base text;
  target text;
begin
  select nullif(btrim(functions_base_url), '') into base from public.session_feature_flags where id;
  if to_regclass('cron.job') is not null then
    execute 'select jobid from cron.job where jobname = $1' into existing using 'session-low-alerts';
    if existing is not null then
      execute 'select cron.unschedule($1)' using existing;
    end if;
  end if;
  if base is null then
    raise notice 'session-low-alerts was not scheduled because functions_base_url is empty.';
    return null;
  end if;
  target := base || '/functions/v1/session-low-alerts';
  if to_regclass('cron.job') is not null
     and to_regprocedure('net.http_post(text,jsonb,jsonb,integer)') is not null then
    execute 'select cron.schedule($1, $2, $3)' using
      'session-low-alerts',
      '7 * * * *',
      format($cron$select net.http_post(url := %L, headers := jsonb_build_object('Content-Type','application/json','x-cron-secret',(select public.cron_vault_secret())), body := '{}'::jsonb, timeout_milliseconds := 120000);$cron$,
        target);
  end if;
  return target;
end;
$$;

revoke all on function public.schedule_session_low_alerts() from public, anon, authenticated;
grant execute on function public.schedule_session_low_alerts() to service_role;

select public.schedule_session_low_alerts();

notify pgrst, 'reload schema';
