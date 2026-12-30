-- Keep the primary membership on an entry that still has sessions.
--
-- Do not apply this to the live database until the owner says so.
-- Nothing here calls Stripe, changes a session count, a price, or a
-- payment, or ends a used-up package. The empty entry stays on the
-- account under the other memberships.
--
-- Since 15 Dec a new purchase is its own entry, and it becomes primary
-- only when the client has no other active entry. This file adds the
-- other half of that rule: when the primary entry has no sessions left
-- and another open entry still does, that other entry becomes primary.
-- Both stored fields move together: plans[].primary and
-- clients.membership_plan_id.
--
-- A primary that still has sessions is left alone, including one the
-- owner just chose. Choosing an empty entry while another open entry
-- still has sessions does not stick: the entry with sessions is primary.
--
-- Which entry wins when several still have sessions:
--   1. one that is not frozen
--   2. a recurring membership, whose unused sessions expire at the next
--      billing day, before a package
--   3. the oldest start date, so an older package is used before it expires
--   4. the entry id, then the position in the list
--
-- Unlimited plans (no session cap) count as having sessions.
-- A frozen membership is not chosen while an unfrozen entry has sessions.
-- If the frozen entry is the only one with sessions, it becomes primary.
-- A bank payment that is still processing is already an open entry and
-- counts like any other purchase.
-- A membership at 0 stays primary until it refills on the billing day,
-- unless another open entry still has sessions. The hourly job below
-- notices the refill even when no row was written that morning.
-- Undoing a check-in puts the session back. If that entry is the one
-- with sessions and the current primary is empty, it becomes primary.
-- Programs and other entries with no session count are ignored.
--
-- Works whether or not the used-up package migration
-- (20261211120000_session_low_and_package_end.sql) has been applied.
-- That migration is not required, and this file does not create its tables.
--
-- A failure in this switch is logged and swallowed. It must not fail or
-- roll back the check-in, purchase, webhook, or booking that caused it.
--
-- Sessions left means sessions not yet checked in or marked no-show.
-- A session that is booked and not yet used still counts, so the primary
-- does not move just because the last session is on the calendar.
-- Session ownership is the shared package_booking_entries assignment when
-- that table exists. This switch does not write bookedIds.
--
-- A program or other plan with no session count is never made primary by
-- this switch, and a program already in membership_plan_id is left there.
--
-- A client check-in runs as that client. The live guard
-- prevent_membership_self_grant would otherwise put the old plans back.
-- The guard allows the write only when it changes the primary flag and
-- the plan slot, and only from a trigger or a database-owner job.
--
-- Safe to run more than once. Nothing is dropped.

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

create or replace function public.primary_switch_is_on()
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select coalesce((select primary_switch_enabled from public.session_feature_flags where id), false);
$$;

revoke all on function public.primary_switch_is_on() from public, anon, authenticated;
grant execute on function public.primary_switch_is_on() to service_role;

create table if not exists public.primary_switch_errors (
  id uuid primary key default gen_random_uuid(),
  client_id uuid,
  source text not null,
  error text not null,
  created_at timestamptz not null default now()
);

comment on table public.primary_switch_errors is
  'A primary-membership switch that failed. The check-in, purchase, or booking that caused it was kept.';

alter table public.primary_switch_errors enable row level security;
revoke all on table public.primary_switch_errors from public, anon, authenticated;
grant all on table public.primary_switch_errors to service_role;

create or replace function public.primary_access_open(p_entry jsonb, p_today date)
returns boolean
language plpgsql
immutable
set search_path to 'public'
as $$
declare
  ends text;
  due text;
begin
  if p_entry is null or coalesce(p_entry->>'status', '') <> 'active' then
    return false;
  end if;
  if coalesce(p_entry->>'planId', '') = '' then
    return false;
  end if;
  ends := left(coalesce(p_entry->>'endsAt', ''), 10);
  if ends ~ '^\d{4}-\d{2}-\d{2}$' and ends::date < p_today then
    return false;
  end if;
  -- Cash memberships stop covering on the due date, same rule as the app.
  if coalesce(p_entry->>'paymentMethod', '') = 'cash' then
    due := left(coalesce(p_entry->>'renewalDueOn', ''), 10);
    if due ~ '^\d{4}-\d{2}-\d{2}$' and p_today >= due::date then
      return false;
    end if;
  end if;
  return true;
end;
$$;

create or replace function public.primary_access_frozen(p_entry jsonb, p_today date)
returns boolean
language plpgsql
immutable
set search_path to 'public'
as $$
declare
  start_on text;
  until_on text;
begin
  if p_entry is null then
    return false;
  end if;
  until_on := left(coalesce(p_entry->>'heldUntil', ''), 10);
  start_on := left(coalesce(nullif(p_entry->>'frozenFrom', ''), p_entry->>'heldFrom', ''), 10);
  if start_on !~ '^\d{4}-\d{2}-\d{2}$' or until_on !~ '^\d{4}-\d{2}-\d{2}$' then
    return false;
  end if;
  return p_today >= start_on::date and p_today < until_on::date;
end;
$$;

-- Sessions left on one entry. Null means unlimited. Programs return null
-- and are ignored by the caller because they are not access plans.
-- Used sessions are check-ins and no-shows already assigned to this entry.
create or replace function public.primary_entry_sessions_left(
  p_client uuid,
  p_entry jsonb,
  p_used integer
)
returns integer
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  plan jsonb;
  kind text;
  allowance integer;
  today date := timezone('America/Los_Angeles', now())::date;
  anchor integer;
  unpaid boolean := false;
  legacy integer;
  legacy_month text;
  slot text;
  only_one boolean;
  w_key text;
  w_start date;
begin
  if p_entry is null then
    return 0;
  end if;
  select data into plan from public.membership_plans where id = p_entry->>'planId';
  if plan is null then
    return 0;
  end if;
  kind := coalesce(plan->>'kind', '');
  if kind not in ('package', 'membership') then
    return null;
  end if;

  if kind = 'membership' and public.primary_access_frozen(p_entry, today) then
    allowance := greatest(coalesce(nullif(p_entry->>'heldSessions', '')::int, 0), 0);
    if public.membership_stamp_applies(
      p_entry->>'rolloverMonth',
      to_char(today, 'YYYY-MM'),
      today,
      today
    ) then
      allowance := allowance + greatest(coalesce(nullif(p_entry->>'rolloverSessions', '')::int, 0), 0);
    end if;
    return greatest(allowance - greatest(coalesce(p_used, 0), 0), 0);
  end if;

  select c.billing_anchor_day,
         coalesce(c.has_outstanding_balance, false),
         c.session_count_override,
         nullif(c.session_count_override_month, ''),
         c.membership_plan_id
    into anchor, unpaid, legacy, legacy_month, slot
  from public.clients c
  where c.profile_id = p_client;

  if kind = 'membership' then
    select b.period_key, b.period_start
      into w_key, w_start
    from public.membership_billing_window(p_entry, anchor, today, unpaid) b;
  else
    w_key := to_char(today, 'YYYY-MM');
    w_start := today;
  end if;

  select count(*) = 1 into only_one
  from public.clients c
  cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
  where c.profile_id = p_client
    and e->>'planId' = p_entry->>'planId'
    and coalesce(e->>'status', '') = 'active';

  allowance := public.enrollment_session_allowance(
    plan,
    p_entry,
    w_key,
    legacy,
    legacy_month,
    coalesce(only_one, false)
      and slot is not distinct from (p_entry->>'planId')
      and nullif(p_entry->>'maxSessionsOverride', '') is null
  );
  -- Null allowance is unlimited.
  if allowance is null then
    return null;
  end if;
  return greatest(allowance - greatest(coalesce(p_used, 0), 0), 0);
end;
$$;

-- Assign each counted booking to one open entry, the same way the app does:
-- a booking already stored on an entry stays there; otherwise the primary
-- entry if it still has room, otherwise the oldest entry with room.
-- Returns { "used": { entryKey: usedCount }, "ids": { entryKey: [bookingId] } }.
create or replace function public.primary_access_used_counts(p_client uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  today date := timezone('America/Los_Angeles', now())::date;
  plans jsonb;
  slot text;
  anchor integer;
  unpaid boolean := false;
  entry jsonb;
  plan jsonb;
  kind text;
  idx integer := 0;
  n integer;
  rows jsonb := '[]'::jsonb;
  primary_key text;
  marked integer := 0;
  slot_hits integer := 0;
  booking record;
  chosen text;
  used jsonb := '{}'::jsonb;
  occupying jsonb := '{}'::jsonb;
  claimed jsonb := '{}'::jsonb;
  ids jsonb := '{}'::jsonb;
  bid text;
  cand_start text;
  allowance integer;
  left_n integer;
  room boolean;
  started boolean;
  candidate jsonb;
  oldest jsonb;
begin
  select c.plans, c.membership_plan_id, c.billing_anchor_day, coalesce(c.has_outstanding_balance, false)
    into plans, slot, anchor, unpaid
  from public.clients c
  where c.profile_id = p_client;
  if plans is null or jsonb_typeof(plans) <> 'array' then
    return '{}'::jsonb;
  end if;

  n := jsonb_array_length(plans);
  for idx in 0 .. n - 1 loop
    entry := plans -> idx;
    if not public.primary_access_open(entry, today) then
      continue;
    end if;
    select data into plan from public.membership_plans where id = entry->>'planId';
    kind := coalesce(plan->>'kind', '');
    if kind not in ('package', 'membership') then
      continue;
    end if;
    rows := rows || jsonb_build_array(jsonb_build_object(
      'idx', idx,
      'key', case
        when nullif(btrim(coalesce(entry->>'entryId', '')), '') is not null then btrim(entry->>'entryId')
        else 'legacy:' || coalesce(entry->>'planId', '') || ':' || left(coalesce(entry->>'startDate', ''), 10) || ':' || idx::text
      end,
      'planId', entry->>'planId',
      'kind', kind,
      'start', coalesce(entry->>'startDate', ''),
      'primary', coalesce((entry->>'primary')::boolean, false),
      'entry', entry
    ));
    if coalesce((entry->>'primary')::boolean, false) then
      marked := marked + 1;
      if marked = 1 then
        primary_key := case
          when nullif(btrim(coalesce(entry->>'entryId', '')), '') is not null then btrim(entry->>'entryId')
          else 'legacy:' || coalesce(entry->>'planId', '') || ':' || left(coalesce(entry->>'startDate', ''), 10) || ':' || idx::text
        end;
      end if;
    end if;
    if slot is not null and entry->>'planId' = slot then
      slot_hits := slot_hits + 1;
    end if;
  end loop;

  if primary_key is null and slot_hits = 1 then
    select r->>'key' into primary_key
    from jsonb_array_elements(rows) r
    where r->>'planId' = slot
    limit 1;
  end if;
  if primary_key is null then
    select r->>'key' into primary_key
    from jsonb_array_elements(rows) r
    order by r->>'start', (r->>'idx')::int
    limit 1;
  end if;

  -- Bookings already counted on an entry stay on that entry.
  for candidate in select value from jsonb_array_elements(rows)
  loop
    used := used || jsonb_build_object(candidate->>'key', 0);
    occupying := occupying || jsonb_build_object(candidate->>'key', 0);
    ids := ids || jsonb_build_object(candidate->>'key', '[]'::jsonb);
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
    chosen := claimed ->> booking.id;
    -- A stored purchase assignment wins. A booking already counted on an
    -- ended or cancelled purchase stays there, so a later purchase of the
    -- same package is not charged for it.
    if to_regclass('public.package_booking_entries') is not null
       and exists (
         select 1 from public.membership_plans mp
         where mp.id = booking.plan_id and coalesce(mp.data->>'kind', '') = 'package'
       ) then
      if chosen is null then
        select e.entry_key, e.entry_id, e.entry_start::text
          into chosen, bid, cand_start
        from public.package_booking_entries e
        where e.booking_id = booking.id::uuid
          and e.client_id = p_client;
      end if;
      if chosen is null then
        -- Not assigned yet. Do not guess; the repair job assigns it.
        continue;
      end if;
      select r->>'key' into chosen
      from jsonb_array_elements(rows) r
      where r->>'key' = chosen
         or (nullif(bid, '') is not null and r->>'planId' = booking.plan_id and coalesce(r->'entry'->>'entryId', '') = bid)
         or (nullif(bid, '') is null and r->>'planId' = booking.plan_id and coalesce(r->>'start', '') = coalesce(cand_start, ''))
      limit 1;
      if chosen is null then
        continue;
      end if;
    elsif chosen is null and to_regclass('public.package_booking_entries') is not null then
      select e.entry_key, e.entry_id, e.entry_start::text
        into chosen, bid, cand_start
      from public.package_booking_entries e
      where e.booking_id = booking.id::uuid
        and e.client_id = p_client;
      if chosen is not null then
        select r->>'key' into chosen
        from jsonb_array_elements(rows) r
        where r->>'key' = chosen
           or (nullif(bid, '') is not null and r->>'planId' = booking.plan_id and coalesce(r->'entry'->>'entryId', '') = bid)
           or (nullif(bid, '') is null and r->>'planId' = booking.plan_id and coalesce(r->>'start', '') = coalesce(cand_start, ''))
        limit 1;
        if chosen is null then
          -- Assigned to a purchase that is no longer open. Do not count it
          -- against a current entry.
          continue;
        end if;
      end if;
    end if;
    if chosen is null and not exists (
      select 1 from jsonb_array_elements(rows) r
      where r->>'planId' = booking.plan_id
        and (coalesce(r->>'start', '') = '' or (r->>'start') <= booking.date::text)
    ) then
      -- Every current purchase of this package started after the session.
      -- It belongs to an earlier purchase.
      continue;
    end if;
    if chosen is null then
      -- Membership bookings outside the paid window, or inside a freeze
      -- window, do not count against the normal allowance.
      if exists (
        select 1 from jsonb_array_elements(rows) r
        where r->>'planId' = booking.plan_id and r->>'kind' = 'membership'
      ) then
        if not exists (
          select 1
          from jsonb_array_elements(rows) r
          cross join lateral public.membership_billing_window(r->'entry', anchor, today, unpaid) w
          where r->>'planId' = booking.plan_id
            and r->>'kind' = 'membership'
            and (
              (
                public.primary_access_frozen(r->'entry', today)
                and booking.date >= coalesce(nullif(r->'entry'->>'heldFrom', '')::date, booking.date)
                and booking.date < nullif(r->'entry'->>'heldUntil', '')::date
              )
              or (
                not public.primary_access_frozen(r->'entry', today)
                and public.membership_date_in_window(booking.date, w.period_start, w.period_end, w.open_ended)
                and not (
                  nullif(r->'entry'->>'heldUntil', '') is not null
                  and booking.date >= coalesce(nullif(r->'entry'->>'frozenFrom', '')::date, nullif(r->'entry'->>'heldFrom', '')::date)
                  and booking.date < nullif(r->'entry'->>'heldUntil', '')::date
                )
              )
            )
        ) then
          continue;
        end if;
      end if;

      chosen := null;
      -- Primary first, when this booking belongs to that plan and the
      -- primary still has room.
      select r into candidate
      from jsonb_array_elements(rows) r
      where r->>'key' = primary_key
        and r->>'planId' = booking.plan_id
      limit 1;
      if candidate is not null then
        started := coalesce(candidate->>'start', '') = '' or (candidate->>'start') <= booking.date::text;
        allowance := public.primary_entry_sessions_left(p_client, candidate->'entry', 0);
        room := allowance is null or coalesce((occupying ->> (candidate->>'key'))::int, 0) < allowance;
        if started and room then
          chosen := candidate->>'key';
        end if;
      end if;

      if chosen is null then
        for oldest in
          select r
          from jsonb_array_elements(rows) r
          where r->>'planId' = booking.plan_id
            and (coalesce(r->>'start', '') = '' or (r->>'start') <= booking.date::text)
          order by r->>'start', (r->>'idx')::int
        loop
          allowance := public.primary_entry_sessions_left(p_client, oldest->'entry', 0);
          room := allowance is null or coalesce((occupying ->> (oldest->>'key'))::int, 0) < allowance;
          if room then
            chosen := oldest->>'key';
            exit;
          end if;
        end loop;
      end if;

      if chosen is null then
        select r->>'key' into chosen
        from jsonb_array_elements(rows) r
        where r->>'planId' = booking.plan_id
        order by case when r->>'key' = primary_key then 0 else 1 end, r->>'start', (r->>'idx')::int
        limit 1;
      end if;
    end if;

    if chosen is null then
      continue;
    end if;
    occupying := jsonb_set(occupying, array[chosen], to_jsonb(coalesce((occupying ->> chosen)::int, 0) + 1));
    ids := jsonb_set(ids, array[chosen], coalesce(ids -> chosen, '[]'::jsonb) || jsonb_build_array(booking.id));
    if booking.attendance_status in ('checked-in', 'no-show') then
      used := jsonb_set(used, array[chosen], to_jsonb(coalesce((used ->> chosen)::int, 0) + 1));
    end if;
  end loop;

  return jsonb_build_object('used', used, 'ids', ids);
end;
$$;

create or replace function public.sync_primary_membership(p_client uuid)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  today date := timezone('America/Los_Angeles', now())::date;
  plans jsonb;
  slot text;
  counted jsonb;
  used jsonb;
  assigned jsonb;
  entry jsonb;
  plan jsonb;
  kind text;
  idx integer;
  n integer;
  key text;
  left_n integer;
  frozen boolean;
  primary_idx integer := -1;
  primary_left integer;
  primary_unlimited boolean := false;
  winner_idx integer := -1;
  winner_frozen boolean := true;
  winner_kind text;
  winner_start text;
  winner_key text;
  cand_frozen boolean;
  cand_kind text;
  cand_start text;
  cand_key text;
  better boolean;
  next jsonb := '[]'::jsonb;
  changed boolean := false;
  new_slot text;
  ids jsonb;
begin
  if p_client is null then
    return false;
  end if;
  if pg_trigger_depth() > 1 then
    return false;
  end if;
  if to_regprocedure('public.primary_switch_is_on()') is not null
     and not public.primary_switch_is_on() then
    return false;
  end if;
  if to_regprocedure('public.repair_package_booking_entries()') is not null then
    perform public.repair_package_booking_entries();
  end if;

  select c.plans, c.membership_plan_id into plans, slot
  from public.clients c
  where c.profile_id = p_client
  for update;
  if plans is null or jsonb_typeof(plans) <> 'array' then
    return false;
  end if;

  counted := public.primary_access_used_counts(p_client);
  used := coalesce(counted -> 'used', '{}'::jsonb);
  assigned := coalesce(counted -> 'ids', '{}'::jsonb);
  n := jsonb_array_length(plans);

  -- Current primary among open access entries.
  for idx in 0 .. n - 1 loop
    entry := plans -> idx;
    if not public.primary_access_open(entry, today) then
      continue;
    end if;
    select data into plan from public.membership_plans where id = entry->>'planId';
    if coalesce(plan->>'kind', '') not in ('package', 'membership') then
      continue;
    end if;
    if coalesce((entry->>'primary')::boolean, false) then
      primary_idx := idx;
      exit;
    end if;
  end loop;
  if primary_idx < 0 and slot is not null then
    for idx in 0 .. n - 1 loop
      entry := plans -> idx;
      if public.primary_access_open(entry, today) and entry->>'planId' = slot then
        select data into plan from public.membership_plans where id = entry->>'planId';
        if coalesce(plan->>'kind', '') in ('package', 'membership') then
          if primary_idx >= 0 then
            primary_idx := -2; -- more than one, fall through to oldest
            exit;
          end if;
          primary_idx := idx;
        end if;
      end if;
    end loop;
    if primary_idx = -2 then
      primary_idx := -1;
    end if;
  end if;
  if primary_idx < 0 then
    for idx in 0 .. n - 1 loop
      entry := plans -> idx;
      if not public.primary_access_open(entry, today) then
        continue;
      end if;
      select data into plan from public.membership_plans where id = entry->>'planId';
      if coalesce(plan->>'kind', '') not in ('package', 'membership') then
        continue;
      end if;
      if primary_idx < 0
         or coalesce(entry->>'startDate', '') < coalesce(plans -> primary_idx ->> 'startDate', '')
         or (
           coalesce(entry->>'startDate', '') = coalesce(plans -> primary_idx ->> 'startDate', '')
           and idx < primary_idx
         ) then
        primary_idx := idx;
      end if;
    end loop;
  end if;

  if primary_idx < 0 then
    return false;
  end if;

  entry := plans -> primary_idx;
  key := case
    when nullif(btrim(coalesce(entry->>'entryId', '')), '') is not null then btrim(entry->>'entryId')
    else 'legacy:' || coalesce(entry->>'planId', '') || ':' || left(coalesce(entry->>'startDate', ''), 10) || ':' || primary_idx::text
  end;
  primary_left := public.primary_entry_sessions_left(p_client, entry, coalesce((used ->> key)::int, 0));
  primary_unlimited := primary_left is null;
  -- A program in the membership slot is not a session plan. Leave it.
  if slot is not null and exists (
    select 1 from public.membership_plans mp
    where mp.id = slot
      and coalesce(mp.data->>'kind', '') in ('program', 'nutritionProgram')
  ) then
    return false;
  end if;

  -- A primary that still has sessions stays primary. Do not rewrite the
  -- row just to stamp a missing flag: the app already treats the slot,
  -- or the oldest open entry, as primary when no flag is stored.
  if primary_unlimited or coalesce(primary_left, 0) > 0 then
    if slot is not distinct from (plans -> primary_idx ->> 'planId')
       and not exists (
         select 1
         from jsonb_array_elements(plans) closed
         where coalesce((closed->>'primary')::boolean, false)
           and not public.primary_access_open(closed, today)
       ) then
      return false;
    end if;
    winner_idx := primary_idx;
  else
    for idx in 0 .. n - 1 loop
      entry := plans -> idx;
      if not public.primary_access_open(entry, today) then
        continue;
      end if;
      select data into plan from public.membership_plans where id = entry->>'planId';
      cand_kind := coalesce(plan->>'kind', '');
      if cand_kind not in ('package', 'membership') then
        continue;
      end if;
      cand_key := case
        when nullif(btrim(coalesce(entry->>'entryId', '')), '') is not null then btrim(entry->>'entryId')
        else 'legacy:' || coalesce(entry->>'planId', '') || ':' || left(coalesce(entry->>'startDate', ''), 10) || ':' || idx::text
      end;
      left_n := public.primary_entry_sessions_left(p_client, entry, coalesce((used ->> cand_key)::int, 0));
      if left_n is not null and left_n <= 0 then
        continue;
      end if;
      cand_frozen := public.primary_access_frozen(entry, today);
      cand_start := coalesce(entry->>'startDate', '');
      better := false;
      if winner_idx < 0 then
        better := true;
      elsif winner_frozen and not cand_frozen then
        better := true;
      elsif winner_frozen = cand_frozen then
        if winner_kind is distinct from 'membership' and cand_kind = 'membership' then
          better := true;
        elsif (winner_kind = 'membership') = (cand_kind = 'membership') then
          if cand_start < winner_start or (cand_start = winner_start and cand_key < winner_key) then
            better := true;
          end if;
        end if;
      end if;
      if better then
        winner_idx := idx;
        winner_frozen := cand_frozen;
        winner_kind := cand_kind;
        winner_start := cand_start;
        winner_key := cand_key;
      end if;
    end loop;
    -- Every open entry is empty. Leave the current primary where it is.
    if winner_idx < 0 then
      winner_idx := primary_idx;
    end if;
  end if;

  new_slot := plans -> winner_idx ->> 'planId';

  -- Rebuild primary flags. Stamp the booking ids that are already counted
  -- on each entry so a change of primary does not move a session count.
  for idx in 0 .. n - 1 loop
    entry := plans -> idx;
    select data into plan from public.membership_plans where id = entry->>'planId';
    kind := coalesce(plan->>'kind', '');
    if kind in ('package', 'membership') and not public.primary_access_open(entry, today)
       and coalesce((entry->>'primary')::boolean, false) then
      entry := entry - 'primary';
      changed := true;
    end if;
    if kind in ('package', 'membership') and public.primary_access_open(entry, today) then
      -- Non-session entries are copied through unchanged, including any
      -- primary flag an older row might carry.
      key := case
        when nullif(btrim(coalesce(entry->>'entryId', '')), '') is not null then btrim(entry->>'entryId')
        else 'legacy:' || coalesce(entry->>'planId', '') || ':' || left(coalesce(entry->>'startDate', ''), 10) || ':' || idx::text
      end;
      -- Session ownership lives in package_booking_entries. Do not write
      -- bookedIds here; a wrong list would stick after a rebuy.
      if idx = winner_idx then
        if coalesce((entry->>'primary')::boolean, false) is not true then
          changed := true;
        end if;
        entry := entry || jsonb_build_object('primary', true);
      else
        if coalesce((entry->>'primary')::boolean, false) then
          changed := true;
        end if;
        entry := entry - 'primary';
      end if;
    end if;
    next := next || jsonb_build_array(entry);
  end loop;

  if slot is distinct from new_slot then
    changed := true;
  end if;
  if not changed then
    -- Flags may already be right while membership_plan_id drifted.
    if slot is not distinct from new_slot then
      return false;
    end if;
  end if;

  -- Display primary can move. The billing slot moves only when that cannot
  -- attach the live subscription to a different purchase. A client whose
  -- slot subscription belongs to another purchase keeps membership_plan_id
  -- and stripe_subscription_id on that billed purchase. The new app reads
  -- plans[].primary. An installed app still shows membership_plan_id.
  update public.clients
     set plans = next,
         membership_plan_id = case
           when nullif(btrim(coalesce(stripe_subscription_id, '')), '') is null then new_slot
           when exists (
             select 1
             from jsonb_array_elements(next) billed
             where billed->>'subscriptionId' = stripe_subscription_id
               and billed->>'planId' = new_slot
               and coalesce(billed->>'status', '') = 'active'
           ) then new_slot
           when not exists (
             select 1 from jsonb_array_elements(next) billed
             where billed->>'subscriptionId' = stripe_subscription_id
           ) and membership_plan_id is not distinct from new_slot then new_slot
           else membership_plan_id
         end
   where profile_id = p_client;
  return true;
end;
$$;

create or replace function public.sync_primary_memberships()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  client_id uuid;
  n integer := 0;
begin
  if to_regprocedure('public.primary_switch_is_on()') is not null
     and not public.primary_switch_is_on() then
    return 0;
  end if;
  for client_id in
    select c.profile_id
    from public.clients c
    where (
      select count(*)
      from jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
      where coalesce(e->>'status', '') = 'active'
    ) > 1
  loop
    begin
      if public.sync_primary_membership(client_id) then
        n := n + 1;
      end if;
    exception when others then
      insert into public.primary_switch_errors (client_id, source, error)
      values (client_id, 'hourly', SQLERRM);
      raise warning 'primary switch failed for %: %', client_id, SQLERRM;
    end;
  end loop;
  return n;
end;
$$;

create or replace function public.trg_sync_primary_on_client()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if pg_trigger_depth() > 1 then
    return new;
  end if;
  begin
    perform public.sync_primary_membership(new.profile_id);
  exception when others then
    begin
      insert into public.primary_switch_errors (client_id, source, error)
      values (new.profile_id, 'clients', SQLERRM);
    exception when others then
      null;
    end;
    raise warning 'primary switch failed for %: %', new.profile_id, SQLERRM;
  end;
  return new;
end;
$$;

create or replace function public.trg_sync_primary_on_booking()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  client_id uuid;
begin
  if pg_trigger_depth() > 1 then
    return coalesce(new, old);
  end if;
  client_id := coalesce(new.client_id, old.client_id);
  if client_id is not null then
    begin
      perform public.sync_primary_membership(client_id);
    exception when others then
      begin
        insert into public.primary_switch_errors (client_id, source, error)
        values (client_id, 'bookings', SQLERRM);
      exception when others then
        null;
      end;
      raise warning 'primary switch failed for %: %', client_id, SQLERRM;
    end;
  end if;
  if tg_op = 'UPDATE' and old.client_id is distinct from new.client_id and old.client_id is not null then
    begin
      perform public.sync_primary_membership(old.client_id);
    exception when others then
      begin
        insert into public.primary_switch_errors (client_id, source, error)
        values (old.client_id, 'bookings', SQLERRM);
      exception when others then
        null;
      end;
      raise warning 'primary switch failed for %: %', old.client_id, SQLERRM;
    end;
  end if;
  return coalesce(new, old);
end;
$$;

-- A primary switch can move membership_plan_id from a membership onto a
-- package while that membership is still active. That is not a cancel, so
-- it must not queue the gym-membership cancel note.
create or replace function public.gym_membership_cancel_notice()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  today date := (timezone('America/Los_Angeles', now()))::date;
  old_end date;
  new_end date;
  person text;
  was_membership boolean;
  is_membership boolean;
  still_held boolean;
begin
  old_end := nullif(left(btrim(coalesce(old.membership_cancels_at::text, '')), 10), '')::date;
  new_end := nullif(left(btrim(coalesce(new.membership_cancels_at::text, '')), 10), '')::date;
  was_membership := public.gym_notice_plan_is_membership(old.membership_plan_id);
  is_membership := public.gym_notice_plan_is_membership(new.membership_plan_id);
  select p.name into person from public.profiles p where p.id = new.profile_id;

  if was_membership and is_membership and old_end is not null and new_end is null
     and new.membership_plan_id is not distinct from old.membership_plan_id then
    delete from public.gym_membership_pending
     where client_id = new.profile_id
       and kind = 'cancel';
    return new;
  end if;

  if is_membership and new_end is not null and old_end is distinct from new_end then
    perform public.gym_notice_queue_cancel(new.profile_id, person, new_end);
    return new;
  end if;

  if was_membership and not is_membership then
    select exists (
      select 1
      from jsonb_array_elements(coalesce(new.plans, '[]'::jsonb)) e
      where coalesce(e->>'status', '') = 'active'
        and e->>'planId' = old.membership_plan_id
    ) into still_held;
    if not still_held and not exists (
      select 1 from public.gym_membership_pending q
      where q.client_id = new.profile_id and q.kind = 'cancel'
    ) then
      perform public.gym_notice_queue_cancel(new.profile_id, person, today);
    end if;
  end if;

  return new;
exception when others then
  return new;
end;
$$;

-- Keep the live self-grant guard, and let this switch write through it.
create or replace function public.prevent_membership_self_grant()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  new_plan_price integer;
begin
  -- The switch may change only the primary flag and the plan slot, and only
  -- from inside a trigger or a database-owner job. A client cannot set this.
  if (pg_trigger_depth() > 1 or session_user in ('postgres', 'supabase_admin'))
     and new.stripe_customer_id is not distinct from old.stripe_customer_id
     and new.stripe_subscription_id is not distinct from old.stripe_subscription_id
     and new.has_outstanding_balance is not distinct from old.has_outstanding_balance
     and new.outstanding_balance_cents is not distinct from old.outstanding_balance_cents
     and new.outstanding_invoice_id is not distinct from old.outstanding_invoice_id
     and new.outstanding_invoice_url is not distinct from old.outstanding_invoice_url
     and new.outstanding_since is not distinct from old.outstanding_since
     and (
       select coalesce(jsonb_agg(e - 'primary' order by ord), '[]'::jsonb)
       from jsonb_array_elements(coalesce(new.plans, '[]'::jsonb)) with ordinality as t(e, ord)
     ) is not distinct from (
       select coalesce(jsonb_agg(e - 'primary' order by ord), '[]'::jsonb)
       from jsonb_array_elements(coalesce(old.plans, '[]'::jsonb)) with ordinality as t(e, ord)
     )
     and (
       new.membership_plan_id is not distinct from old.membership_plan_id
       or exists (
         select 1 from jsonb_array_elements(coalesce(new.plans, '[]'::jsonb)) e
         where e->>'planId' = new.membership_plan_id
           and coalesce(e->>'status', '') = 'active'
       )
     ) then
    return new;
  end if;

  if auth.role() = 'service_role' or public.current_user_role() in ('coach', 'owner') then
    return new;
  end if;

  if new.stripe_customer_id is distinct from old.stripe_customer_id then
    new.stripe_customer_id := old.stripe_customer_id;
  end if;
  if new.stripe_subscription_id is distinct from old.stripe_subscription_id then
    new.stripe_subscription_id := old.stripe_subscription_id;
  end if;

  if new.has_outstanding_balance is distinct from old.has_outstanding_balance then
    new.has_outstanding_balance := old.has_outstanding_balance;
  end if;
  if new.outstanding_balance_cents is distinct from old.outstanding_balance_cents then
    new.outstanding_balance_cents := old.outstanding_balance_cents;
  end if;
  if new.outstanding_invoice_id is distinct from old.outstanding_invoice_id then
    new.outstanding_invoice_id := old.outstanding_invoice_id;
  end if;
  if new.outstanding_invoice_url is distinct from old.outstanding_invoice_url then
    new.outstanding_invoice_url := old.outstanding_invoice_url;
  end if;
  if new.outstanding_since is distinct from old.outstanding_since then
    new.outstanding_since := old.outstanding_since;
  end if;

  if new.plans is distinct from old.plans then
    new.plans := old.plans;
  end if;

  if new.membership_plan_id is distinct from old.membership_plan_id then
    select coalesce((data->>'priceCents')::integer, 0) into new_plan_price
      from public.membership_plans where id = new.membership_plan_id;

    if old.stripe_subscription_id is not null or coalesce(new_plan_price, 0) > 0 then
      new.membership_plan_id := old.membership_plan_id;
    end if;
  end if;

  return new;
end;
$$;

revoke all on function public.prevent_membership_self_grant() from public, anon, authenticated;

revoke all on function public.primary_access_open(jsonb, date) from public, anon, authenticated;
revoke all on function public.primary_access_frozen(jsonb, date) from public, anon, authenticated;
revoke all on function public.primary_entry_sessions_left(uuid, jsonb, integer) from public, anon, authenticated;
revoke all on function public.primary_access_used_counts(uuid) from public, anon, authenticated;
revoke all on function public.sync_primary_membership(uuid) from public, anon, authenticated;
revoke all on function public.sync_primary_memberships() from public, anon, authenticated;
revoke all on function public.trg_sync_primary_on_client() from public, anon, authenticated;
revoke all on function public.trg_sync_primary_on_booking() from public, anon, authenticated;
revoke all on function public.gym_membership_cancel_notice() from public, anon, authenticated;
revoke all on table public.primary_switch_errors from public, anon, authenticated;

grant execute on function public.sync_primary_membership(uuid) to service_role;
grant execute on function public.sync_primary_memberships() to service_role;
grant all on table public.primary_switch_errors to service_role;

-- Production default privileges grant EXECUTE on new functions, and full
-- table rights, to anon and authenticated. Revoke those explicitly.
do $$ begin
  execute 'revoke maintain on table public.primary_switch_errors from public, anon, authenticated';
exception when syntax_error or feature_not_supported then null;
end $$;

drop trigger if exists trg_sync_primary_on_client on public.clients;
create trigger trg_sync_primary_on_client
  after update of plans, membership_plan_id, session_count_override, session_count_override_month,
    membership_paused, membership_freeze_ends_at, billing_anchor_day, has_outstanding_balance
  on public.clients
  for each row
  execute function public.trg_sync_primary_on_client();

drop trigger if exists trg_sync_primary_on_booking on public.bookings;
create trigger trg_sync_primary_on_booking
  after insert or delete or update of attendance_status, cancelled_at, plan_id, client_id, date, is_physical_assessment
  on public.bookings
  for each row
  execute function public.trg_sync_primary_on_booking();

do $$
declare
  existing bigint;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    select jobid into existing from cron.job where jobname = 'sync-primary-membership';
    if existing is null then
      perform cron.schedule(
        'sync-primary-membership',
        '27 * * * *',
        $cron$select public.sync_primary_memberships();$cron$
      );
    end if;
  end if;
end $$;

notify pgrst, 'reload schema';
