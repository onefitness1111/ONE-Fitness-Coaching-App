-- Count each package booking against exactly one purchase.
--
-- Do not apply this to the live database until the owner says so.
-- Apply this file before the primary switch and before session alerts.
-- Starts from the live definitions of sessions_consumed and
-- sessions_toward_booking_limit. Membership windows stay as they are.
-- client_plan_allowance is not replaced.
--
-- Attribution lives in package_booking_entries. An app or edge function
-- that rewrites clients.plans cannot drop it. Existing bookings are
-- assigned to the purchase that is charged for them today, so current
-- remaining counts stay the same. A later booking goes to the primary
-- purchase if it still has room, otherwise the oldest purchase with room.
-- A booking already assigned stays on that purchase after a check-in is
-- undone, and after that purchase ends.
--
-- primary_switch_enabled and session_low_alerts_enabled start off.
-- This file does not update clients.plans. Nothing here rewrites
-- maxSessionsOverride except the remaining-sessions RPC.

create table if not exists public.package_booking_entries (
  booking_id uuid primary key references public.bookings (id) on delete cascade,
  client_id uuid not null references public.profiles (id) on delete cascade,
  plan_id text not null,
  entry_key text not null,
  entry_id text,
  entry_start date,
  assigned_at timestamptz not null default now()
);

create index if not exists package_booking_entries_client_plan
  on public.package_booking_entries (client_id, plan_id, entry_key);

alter table public.package_booking_entries enable row level security;
revoke all on table public.package_booking_entries from public, anon, authenticated;
grant select on table public.package_booking_entries to authenticated;
grant all on table public.package_booking_entries to service_role;

drop policy if exists package_booking_entries_own_or_staff on public.package_booking_entries;
create policy package_booking_entries_own_or_staff
  on public.package_booking_entries
  for select
  to authenticated
  using (
    client_id = (select auth.uid())
    or public.is_owner()
    or public.is_coach()
  );

create or replace function public.package_entry_match_key(p_entry jsonb, p_index integer)
returns text
language sql
immutable
set search_path to 'public'
as $$
  select case
    when nullif(btrim(coalesce(p_entry->>'entryId', '')), '') is not null
      then btrim(p_entry->>'entryId')
    else 'legacy:' || coalesce(p_entry->>'planId', '') || ':' || left(coalesce(p_entry->>'startDate', ''), 10)
         || ':' || coalesce(p_index, 0)::text
  end;
$$;

revoke all on function public.package_entry_match_key(jsonb, integer) from public, anon, authenticated;
grant execute on function public.package_entry_match_key(jsonb, integer) to service_role;

create table if not exists public.session_feature_flags (
  id boolean primary key default true check (id),
  primary_switch_enabled boolean not null default false,
  session_low_alerts_enabled boolean not null default false,
  alerts_enabled_at timestamptz,
  alerts_first_run_done boolean not null default false
);

insert into public.session_feature_flags (id)
values (true)
on conflict (id) do nothing;

alter table public.session_feature_flags enable row level security;
revoke all on table public.session_feature_flags from public, anon, authenticated;
grant select on table public.session_feature_flags to authenticated;
grant all on table public.session_feature_flags to service_role;

drop policy if exists session_feature_flags_staff_select on public.session_feature_flags;
create policy session_feature_flags_staff_select
  on public.session_feature_flags
  for select
  to authenticated
  using (public.is_owner() or public.is_coach());

create or replace function public.primary_switch_is_on()
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select coalesce((select primary_switch_enabled from public.session_feature_flags where id), false);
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

revoke all on function public.primary_switch_is_on() from public, anon, authenticated;
revoke all on function public.session_low_alerts_are_on() from public, anon, authenticated;
grant execute on function public.primary_switch_is_on() to service_role;
grant execute on function public.session_low_alerts_are_on() to service_role;

alter table public.client_notices add column if not exists entry_key text not null default '';

alter table public.client_notices drop constraint if exists client_notices_one;
alter table public.client_notices
  add constraint client_notices_one unique (client_id, kind, plan_id, enrollment_start, entry_key);

update public.client_notices n
   set entry_key = public.package_entry_match_key(e, (ord - 1)::int)
  from public.clients c
  cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
 where n.client_id = c.profile_id
   and n.entry_key = ''
   and e->>'planId' = n.plan_id
   and (
     n.enrollment_start is null
     or (
       coalesce(e->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}'
       and left(e->>'startDate', 10)::date = n.enrollment_start
     )
   )
   and (
     select count(*)
     from jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) x
     where x->>'planId' = n.plan_id
       and (
         n.enrollment_start is null
         or (
           coalesce(x->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}'
           and left(x->>'startDate', 10)::date = n.enrollment_start
         )
       )
   ) = 1;

create table if not exists public.session_remaining_rpc_guard (
  txid bigint not null,
  client_id uuid not null,
  primary key (txid, client_id)
);
alter table public.session_remaining_rpc_guard enable row level security;
revoke all on table public.session_remaining_rpc_guard from public, anon, authenticated;

-- Assign one booking if it is not already assigned. Existing rows stay put.
create or replace function public.assign_package_booking(p_booking uuid)
returns text
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  b record;
  plans jsonb;
  slot text;
  elem jsonb;
  i integer;
  n integer;
  key text;
  chosen text;
  primary_key text;
  marked integer := 0;
  allowance integer;
  occupying integer;
  plan jsonb;
  best_start text;
  best_index integer;
begin
  select booking_id, entry_key into b from public.package_booking_entries where booking_id = p_booking;
  if found then
    return b.entry_key;
  end if;

  select bk.client_id, bk.plan_id, bk.date, bk.cancelled_at, bk.is_physical_assessment, bk.attendance_status
    into b
  from public.bookings bk
  where bk.id = p_booking;
  if b.client_id is null or b.plan_id is null or b.plan_id like 'single:%' then
    return null;
  end if;
  if coalesce(b.is_physical_assessment, false) then
    return null;
  end if;

  select data into plan from public.membership_plans where id = b.plan_id;
  if coalesce(plan->>'kind', '') is distinct from 'package' then
    return null;
  end if;

  select c.plans, c.membership_plan_id into plans, slot
  from public.clients c where c.profile_id = b.client_id;
  if plans is null or jsonb_typeof(plans) <> 'array' then
    return null;
  end if;

  n := jsonb_array_length(plans);

  -- A session dated before every current purchase belongs to the purchase
  -- that was open then, even if that purchase has since ended.
  if b.date is not null and not exists (
    select 1
    from jsonb_array_elements(plans) e
    where e->>'planId' = b.plan_id
      and coalesce(e->>'status', '') = 'active'
      and (
        coalesce(e->>'startDate', '') = ''
        or left(e->>'startDate', 10) <= b.date::text
      )
  ) then
    select public.package_entry_match_key(e, (ord - 1)::int)
      into chosen
    from jsonb_array_elements(plans) with ordinality as t(e, ord)
    where e->>'planId' = b.plan_id
      and coalesce(e->>'status', '') <> 'active'
      and (
        coalesce(e->>'startDate', '') = ''
        or left(e->>'startDate', 10) <= b.date::text
      )
    order by left(coalesce(e->>'startDate', ''), 10) desc, ord desc
    limit 1;
    if chosen is not null then
      insert into public.package_booking_entries (booking_id, client_id, plan_id, entry_key, entry_id, entry_start)
      select p_booking, b.client_id, b.plan_id, chosen, nullif(plan_elem->>'entryId', ''),
             case when coalesce(plan_elem->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then left(plan_elem->>'startDate', 10)::date end
      from jsonb_array_elements(plans) with ordinality as t(plan_elem, ord)
      where public.package_entry_match_key(plan_elem, (ord - 1)::int) = chosen
      limit 1
      on conflict (booking_id) do nothing;
      return chosen;
    end if;
  end if;

  for i in 0 .. n - 1 loop
    elem := plans -> i;
    if elem->>'planId' is distinct from b.plan_id then
      continue;
    end if;
    if coalesce(elem->>'status', '') <> 'active' then
      continue;
    end if;
    if coalesce((elem->>'primary')::boolean, false) then
      marked := marked + 1;
      if marked = 1 then
        primary_key := public.package_entry_match_key(elem, i);
      end if;
    end if;
  end loop;
  if primary_key is null and slot is not distinct from b.plan_id then
    for i in 0 .. n - 1 loop
      elem := plans -> i;
      if elem->>'planId' = b.plan_id and coalesce(elem->>'status', '') = 'active' then
        primary_key := public.package_entry_match_key(elem, i);
        exit;
      end if;
    end loop;
  end if;

  -- Primary first, when it still has room.
  if primary_key is not null then
    for i in 0 .. n - 1 loop
      elem := plans -> i;
      if public.package_entry_match_key(elem, i) is distinct from primary_key then
        continue;
      end if;
      allowance := public.enrollment_session_allowance(
        plan, elem, to_char(timezone('America/Los_Angeles', now()), 'YYYY-MM'),
        null, null, false
      );
      select count(*) into occupying
      from public.package_booking_entries a
      join public.bookings bk on bk.id = a.booking_id
      where a.client_id = b.client_id
        and a.entry_key = primary_key
        and bk.cancelled_at is null
        and coalesce(bk.attendance_status, '') not in ('early-cancel', 'late-cancel');
      if allowance is null or occupying < allowance then
        chosen := primary_key;
      end if;
    end loop;
  end if;

  if chosen is null then
    best_start := null;
    for i in 0 .. n - 1 loop
      elem := plans -> i;
      if elem->>'planId' is distinct from b.plan_id or coalesce(elem->>'status', '') <> 'active' then
        continue;
      end if;
      key := public.package_entry_match_key(elem, i);
      allowance := public.enrollment_session_allowance(
        plan, elem, to_char(timezone('America/Los_Angeles', now()), 'YYYY-MM'),
        null, null, false
      );
      select count(*) into occupying
      from public.package_booking_entries a
      join public.bookings bk on bk.id = a.booking_id
      where a.client_id = b.client_id
        and a.entry_key = key
        and bk.cancelled_at is null
        and coalesce(bk.attendance_status, '') not in ('early-cancel', 'late-cancel');
      if allowance is not null and occupying >= allowance then
        continue;
      end if;
      if best_start is null
         or coalesce(elem->>'startDate', '') < best_start
         or (coalesce(elem->>'startDate', '') = best_start and i < best_index) then
        best_start := coalesce(elem->>'startDate', '');
        best_index := i;
        chosen := key;
      end if;
    end loop;
  end if;

  if chosen is null then
    chosen := primary_key;
  end if;
  if chosen is null then
    return null;
  end if;

  insert into public.package_booking_entries (booking_id, client_id, plan_id, entry_key, entry_id, entry_start)
  select p_booking, b.client_id, b.plan_id, chosen, nullif(plan_elem->>'entryId', ''),
         case when coalesce(plan_elem->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then left(plan_elem->>'startDate', 10)::date end
  from jsonb_array_elements(plans) with ordinality as t(plan_elem, ord)
  where public.package_entry_match_key(plan_elem, (ord - 1)::int) = chosen
  limit 1
  on conflict (booking_id) do nothing;

  return chosen;
end;
$$;

revoke all on function public.assign_package_booking(uuid) from public, anon, authenticated;
grant execute on function public.assign_package_booking(uuid) to service_role;

-- Go-live backfill uses the same eligibility, pre-start, and allowance
-- rules as a booking assigned after this migration.
create or replace function public.backfill_package_booking_entries()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  n integer := 0;
begin
  for r in
    select b.id
    from public.bookings b
    join public.membership_plans mp on mp.id = b.plan_id
    where coalesce(mp.data->>'kind', '') = 'package'
      and b.plan_id not like 'single:%'
    order by b.client_id, b.date, b.slot_min, b.id
  loop
    if exists (select 1 from public.package_booking_entries where booking_id = r.id) then
      continue;
    end if;
    perform public.assign_package_booking(r.id);
    n := n + 1;
  end loop;
  return n;
end;
$$;

revoke all on function public.backfill_package_booking_entries() from public, anon, authenticated;
grant execute on function public.backfill_package_booking_entries() to service_role;

create or replace function public.repair_package_booking_entries()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  n integer := 0;
begin
  for r in
    select b.id
    from public.bookings b
    join public.membership_plans mp on mp.id = b.plan_id
    left join public.package_booking_entries a on a.booking_id = b.id
    where coalesce(mp.data->>'kind', '') = 'package'
      and b.plan_id not like 'single:%'
      and (
        a.booking_id is null
        or a.plan_id is distinct from b.plan_id
        or a.client_id is distinct from b.client_id
      )
    order by b.client_id, b.date, b.slot_min, b.id
  loop
    delete from public.package_booking_entries where booking_id = r.id;
    perform public.assign_package_booking(r.id);
    n := n + 1;
  end loop;
  return n;
end;
$$;

revoke all on function public.repair_package_booking_entries() from public, anon, authenticated;
grant execute on function public.repair_package_booking_entries() to service_role;

create or replace function public.trg_assign_package_booking()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  begin
    if tg_op = 'UPDATE'
       and (old.plan_id is distinct from new.plan_id or old.client_id is distinct from new.client_id) then
      delete from public.package_booking_entries where booking_id = new.id;
    end if;
    perform public.assign_package_booking(new.id);
  exception when others then
    raise warning 'package assignment skipped: %', sqlerrm;
  end;
  return null;
end;
$$;

revoke all on function public.trg_assign_package_booking() from public, anon, authenticated;

-- Name sorts before the session-state and primary-switch triggers, so a
-- booking is assigned before those triggers count it. The foreign key
-- needs the booking row, so this stays an AFTER trigger.
drop trigger if exists trg_assign_package_booking on public.bookings;
drop trigger if exists trg_a_assign_package_booking on public.bookings;
create trigger trg_a_assign_package_booking
  after insert or update of plan_id, client_id
  on public.bookings
  for each row
  execute function public.trg_assign_package_booking();

create or replace function public.package_booking_counts_now(p_client uuid, p_plan text, p_booking uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1
    from public.package_booking_entries a
    join public.clients c on c.profile_id = a.client_id
    cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
    where a.booking_id = p_booking
      and a.client_id = p_client
      and a.plan_id = p_plan
      and coalesce(e->>'status', '') = 'active'
      and e->>'planId' = p_plan
      and (
        a.entry_key = public.package_entry_match_key(e, (ord - 1)::int)
        or (a.entry_id is not null and a.entry_id = e->>'entryId')
        or (
          a.entry_id is null
          and a.entry_start is not null
          and nullif(e->>'entryId', '') is null
          and a.entry_start = case when coalesce(e->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then left(e->>'startDate', 10)::date end
          and (
            select count(*)
            from jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) x
            where x->>'planId' = p_plan
              and coalesce(x->>'status', '') = 'active'
              and nullif(x->>'entryId', '') is null
              and left(coalesce(x->>'startDate', ''), 10) = a.entry_start::text
          ) = 1
        )
      )
  );
$$;

revoke all on function public.package_booking_counts_now(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.package_booking_counts_now(uuid, text, uuid) to service_role;

create or replace function public.sessions_consumed(p_client uuid, p_plan text)
returns integer
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  kind text;
  today date := timezone('America/Los_Angeles', now())::date;
  anchor integer;
  unpaid boolean := false;
  enrollment jsonb;
  h_from date;
  h_until date;
  h_frozen date;
  hold_start date;
  in_hold boolean := false;
  w_start date;
  w_end date;
  w_open boolean;
  w_key text;
  n integer;
begin
  select coalesce(data->>'kind', '') into kind
  from public.membership_plans where id = p_plan;

  if kind = 'membership' then
    select h.held_from, h.held_until, h.frozen_from
      into h_from, h_until, h_frozen
    from public.client_plan_hold(p_client, p_plan) h;
    hold_start := coalesce(h_frozen, h_from);
    in_hold := hold_start is not null and today >= hold_start and today < h_until;

    select c.billing_anchor_day, coalesce(c.has_outstanding_balance, false)
      into anchor, unpaid
    from public.clients c where c.profile_id = p_client;
    select e into enrollment
    from public.clients c
    cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
    where c.profile_id = p_client
      and e->>'planId' = p_plan
      and coalesce(e->>'status', '') = 'active'
    limit 1;
    select b.period_start, b.period_end, b.open_ended, b.period_key
      into w_start, w_end, w_open, w_key
    from public.membership_billing_window(enrollment, anchor, today, unpaid) b;
  end if;

  select count(*) into n
  from public.bookings b
  where b.client_id = p_client
    and b.cancelled_at is null
    and coalesce(b.is_physical_assessment, false) = false
    and b.attendance_status in ('checked-in', 'no-show')
    and coalesce(b.plan_id, '') not like 'single:%'
    and b.plan_id = p_plan
    and (
      kind is distinct from 'membership'
      or (in_hold and b.date >= coalesce(h_from, hold_start) and b.date < h_until)
      or (
        not in_hold
        and public.membership_date_in_window(b.date, w_start, w_end, w_open)
        and not (hold_start is not null and b.date >= hold_start and b.date < h_until)
      )
    )
    and (
      kind = 'membership'
      or public.package_booking_counts_now(p_client, p_plan, b.id)
    );
  return coalesce(n, 0);
end;
$$;

revoke all on function public.sessions_consumed(uuid, text) from public, anon, authenticated;
grant execute on function public.sessions_consumed(uuid, text) to service_role;

create or replace function public.sessions_toward_booking_limit(
  p_client uuid,
  p_plan text,
  p_except uuid
)
returns integer
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  kind text;
  today date := timezone('America/Los_Angeles', now())::date;
  anchor integer;
  unpaid boolean := false;
  enrollment jsonb;
  h_from date;
  h_until date;
  h_frozen date;
  hold_start date;
  in_hold boolean := false;
  w_start date;
  w_end date;
  w_open boolean;
  w_key text;
  n integer;
begin
  select coalesce(data->>'kind', '') into kind
  from public.membership_plans where id = p_plan;

  if kind = 'membership' then
    select h.held_from, h.held_until, h.frozen_from
      into h_from, h_until, h_frozen
    from public.client_plan_hold(p_client, p_plan) h;
    hold_start := coalesce(h_frozen, h_from);
    in_hold := hold_start is not null and today >= hold_start and today < h_until;

    select c.billing_anchor_day, coalesce(c.has_outstanding_balance, false)
      into anchor, unpaid
    from public.clients c where c.profile_id = p_client;
    select e into enrollment
    from public.clients c
    cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
    where c.profile_id = p_client
      and e->>'planId' = p_plan
      and coalesce(e->>'status', '') = 'active'
    limit 1;
    select b.period_start, b.period_end, b.open_ended, b.period_key
      into w_start, w_end, w_open, w_key
    from public.membership_billing_window(enrollment, anchor, today, unpaid) b;
  end if;

  select count(*) into n
  from public.bookings b
  where b.client_id = p_client
    and (p_except is null or b.id is distinct from p_except)
    and b.cancelled_at is null
    and coalesce(b.is_physical_assessment, false) = false
    and coalesce(b.attendance_status, '') not in ('early-cancel', 'late-cancel')
    and coalesce(b.plan_id, '') not like 'single:%'
    and b.plan_id = p_plan
    and (
      kind is distinct from 'membership'
      or (in_hold and b.date >= coalesce(h_from, hold_start) and b.date < h_until)
      or (
        not in_hold
        and public.membership_date_in_window(b.date, w_start, w_end, w_open)
        and not (hold_start is not null and b.date >= hold_start and b.date < h_until)
      )
    )
    and (
      kind = 'membership'
      or public.package_booking_counts_now(p_client, p_plan, b.id)
    );
  return coalesce(n, 0);
end;
$$;

revoke all on function public.sessions_toward_booking_limit(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.sessions_toward_booking_limit(uuid, text, uuid) to authenticated, service_role;

-- A new package purchase closes the previous purchase's open renewal notices.
-- This trigger writes notices only. It does not rewrite plans.
create or replace function public.dismiss_prior_package_renewal_notices()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  incoming jsonb;
  prior jsonb;
  kind text;
  incoming_key text;
  incoming_ord integer;
begin
  if new.plans is null or jsonb_typeof(new.plans) <> 'array' then
    return new;
  end if;
  begin
  for incoming, incoming_ord in
    select value, ordinality::int from jsonb_array_elements(new.plans) with ordinality
  loop
    select data->>'kind' into kind from public.membership_plans where id = incoming->>'planId';
    if kind is distinct from 'package' or coalesce(incoming->>'status', '') <> 'active' then
      continue;
    end if;
    prior := null;
    if tg_op = 'UPDATE' and old.plans is not null then
      select e into prior
      from jsonb_array_elements(old.plans) e
      where e->>'planId' is not distinct from incoming->>'planId'
        and (
          (nullif(incoming->>'entryId', '') is not null and e->>'entryId' = incoming->>'entryId')
          or (
            nullif(incoming->>'entryId', '') is null
            and coalesce(e->>'startDate', '') = coalesce(incoming->>'startDate', '')
          )
        )
      limit 1;
    end if;
    if prior is null then
      incoming_key := public.package_entry_match_key(incoming, incoming_ord - 1);
      update public.client_notices
         set dismissed_at = now()
       where client_id = new.profile_id
         and plan_id = incoming->>'planId'
         and client_notices.kind in ('package_full', 'package_discount', 'package_used_up')
         and dismissed_at is null
         and entry_key is distinct from incoming_key;
    end if;
  end loop;
  exception when others then
    raise warning 'prior renewal notice dismiss skipped: %', sqlerrm;
  end;
  return new;
end;
$$;

revoke all on function public.dismiss_prior_package_renewal_notices() from public, anon, authenticated;

drop trigger if exists dismiss_prior_package_renewal_notices on public.clients;
create trigger dismiss_prior_package_renewal_notices
  after insert or update of plans on public.clients
  for each row
  execute function public.dismiss_prior_package_renewal_notices();

create or replace function public.client_session_counts(p_client uuid)
returns table (
  entry_key text,
  plan_id text,
  used integer,
  occupying integer,
  allowance integer,
  sessions_left integer
)
language plpgsql
volatile
security definer
set search_path to 'public'
as $$
begin
  if auth.uid() is null then
    return;
  end if;
  if auth.uid() is distinct from p_client
     and not public.is_owner()
     and not public.is_coach() then
    return;
  end if;
  perform public.repair_package_booking_entries();
  if to_regprocedure('public.session_entry_counts(uuid)') is not null then
    return query execute
      'select c.entry_key, c.plan_id, c.used, c.occupying, c.allowance, c.sessions_left
         from public.session_entry_counts($1) c'
      using p_client;
    return;
  end if;
  return query
  select public.package_entry_match_key(e, (ord - 1)::int),
         e->>'planId',
         (
           select count(*)::int
           from public.package_booking_entries a
           join public.bookings b on b.id = a.booking_id
           where a.client_id = p_client
             and a.entry_key = public.package_entry_match_key(e, (ord - 1)::int)
             and b.cancelled_at is null
             and b.attendance_status in ('checked-in', 'no-show')
         ),
         (
           select count(*)::int
           from public.package_booking_entries a
           join public.bookings b on b.id = a.booking_id
           where a.client_id = p_client
             and a.entry_key = public.package_entry_match_key(e, (ord - 1)::int)
             and b.cancelled_at is null
             and coalesce(b.attendance_status, '') not in ('early-cancel', 'late-cancel')
         ),
         public.enrollment_session_allowance(
           mp.data, e, to_char(timezone('America/Los_Angeles', now()), 'YYYY-MM'),
           null, null, false
         ),
         null::integer
  from public.clients c
  cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
  join public.membership_plans mp on mp.id = e->>'planId'
  where c.profile_id = p_client
    and coalesce(e->>'status', '') = 'active'
    and coalesce(mp.data->>'kind', '') = 'package';
end;
$$;

revoke all on function public.client_session_counts(uuid) from public, anon, authenticated;
grant execute on function public.client_session_counts(uuid) to authenticated, service_role;

create or replace function public.set_entry_sessions_remaining(
  p_client uuid,
  p_entry_key text,
  p_remaining integer
)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  plans jsonb;
  next jsonb := '[]'::jsonb;
  elem jsonb;
  i integer := 0;
  key text;
  used_n integer := 0;
  found_entry boolean := false;
begin
  if auth.uid() is null
     or not (
       public.is_owner()
       or public.has_coach_permission(auth.uid(), 'edit_plans')
     ) then
    raise exception 'Not allowed.';
  end if;
  if not exists (
    select 1
    from public.clients c
    cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
    join public.membership_plans mp on mp.id = e->>'planId'
    where c.profile_id = p_client
      and public.package_entry_match_key(e, (ord - 1)::int) = p_entry_key
      and coalesce(mp.data->>'kind', '') = 'package'
  ) then
    raise exception 'Remaining sessions on a membership are saved with the plan.';
  end if;
  if p_remaining is not null and p_remaining < 0 then
    raise exception 'Remaining sessions cannot be negative.';
  end if;
  perform public.repair_package_booking_entries();
  select c.plans into plans from public.clients c where c.profile_id = p_client for update;
  if plans is null then
    raise exception 'Client not found.';
  end if;
  if to_regprocedure('public.session_entry_counts(uuid)') is null then
    raise exception 'Session counts are not installed.';
  end if;
  execute 'select used from public.session_entry_counts($1) where entry_key = $2'
    into used_n using p_client, p_entry_key;
  if used_n is null then
    raise exception 'No session count for that purchase.';
  end if;
  for elem in select value from jsonb_array_elements(plans)
  loop
    key := public.package_entry_match_key(elem, i);
    if key = p_entry_key then
      found_entry := true;
      if p_remaining is null then
        elem := elem - 'maxSessionsOverride' - 'maxSessionsOverrideMonth';
      else
        elem := elem || jsonb_build_object('maxSessionsOverride', p_remaining + used_n);
      end if;
    end if;
    next := next || jsonb_build_array(elem);
    i := i + 1;
  end loop;
  if not found_entry then
    raise exception 'Purchase not found.';
  end if;
  insert into public.session_remaining_rpc_guard (txid, client_id)
  values (txid_current(), p_client)
  on conflict do nothing;
  update public.clients set plans = next where profile_id = p_client;
  delete from public.session_remaining_rpc_guard
   where txid = txid_current() and client_id = p_client;
end;
$$;

revoke all on function public.set_entry_sessions_remaining(uuid, text, integer) from public, anon, authenticated;
grant execute on function public.set_entry_sessions_remaining(uuid, text, integer) to authenticated, service_role;

-- Installed apps still save remaining sessions by writing plans.
-- Memberships and a package with no earlier purchase keep that path.
-- A rebought package is the only case where that math counts the old
-- purchase. Reject that write with an error. Do not silently restore
-- the old number. The SQL owner (auth.role() is null) and the service
-- role pass through.
create or replace function public.guard_plan_session_override()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  i integer;
  j integer;
  old_elem jsonb;
  new_elem jsonb;
  n integer;
  old_n integer;
  new_n integer;
  best integer;
  best_score integer;
  score integer;
  hits integer;
  plan_kind text;
  rebuy boolean;
  pair integer[];
  claimed boolean[];
begin
  if auth.role() is null or auth.role() = 'service_role' then
    return new;
  end if;
  if exists (
    select 1 from public.session_remaining_rpc_guard g
    where g.txid = txid_current() and g.client_id = new.profile_id
  ) then
    return new;
  end if;
  if new.plans is null or old.plans is null
     or jsonb_typeof(new.plans) <> 'array' or jsonb_typeof(old.plans) <> 'array' then
    return new;
  end if;
  old_n := jsonb_array_length(old.plans);
  new_n := jsonb_array_length(new.plans);
  pair := array_fill(-1, array[greatest(new_n, 1)]);
  claimed := array_fill(false, array[greatest(old_n, 1)]);

  -- Pair each old entry with at most one new entry. A new purchase that
  -- does not continue an old entry is not an edit, even when it is the
  -- second purchase of the same package.
  for j in 0 .. old_n - 1 loop
    old_elem := old.plans -> j;
    hits := 0;
    best := -1;
    best_score := -1;
    for i in 0 .. new_n - 1 loop
      if pair[i + 1] >= 0 then
        continue;
      end if;
      new_elem := new.plans -> i;
      if nullif(old_elem->>'entryId', '') is not null then
        if new_elem->>'entryId' is distinct from old_elem->>'entryId' then
          continue;
        end if;
      elsif nullif(new_elem->>'entryId', '') is not null
         or new_elem->>'planId' is distinct from old_elem->>'planId'
         or coalesce(new_elem->>'startDate', '') is distinct from coalesce(old_elem->>'startDate', '')
         or coalesce(new_elem->>'paymentIntentId', new_elem->>'cashReceiptKey', '')
            is distinct from coalesce(old_elem->>'paymentIntentId', old_elem->>'cashReceiptKey', '') then
        continue;
      end if;
      hits := hits + 1;
      score := 0;
      if new_elem->>'maxSessionsOverride' is not distinct from old_elem->>'maxSessionsOverride' then
        score := score + 4;
      end if;
      if new_elem->>'status' is not distinct from old_elem->>'status' then
        score := score + 2;
      end if;
      if old_n = new_n and i = j then
        score := score + 1;
      end if;
      if score > best_score
         or (score = best_score and new_elem = old_elem) then
        best_score := score;
        best := i;
      end if;
    end loop;
    if hits > 0 and best >= 0 then
      pair[best + 1] := j;
      claimed[j + 1] := true;
    end if;
  end loop;

  for i in 0 .. new_n - 1 loop
    if pair[i + 1] >= 0 then
      continue;
    end if;
    new_elem := new.plans -> i;
    if old_n = new_n
       and not claimed[i + 1]
       and (old.plans -> i)->>'planId' is not distinct from new_elem->>'planId' then
      pair[i + 1] := i;
      claimed[i + 1] := true;
    end if;
  end loop;

  for i in 0 .. new_n - 1 loop
    if pair[i + 1] >= 0 then
      continue;
    end if;
    new_elem := new.plans -> i;
    if nullif(new_elem->>'entryId', '') is not null then
      continue;
    end if;
    hits := 0;
    best := -1;
    for j in 0 .. old_n - 1 loop
      if claimed[j + 1] then
        continue;
      end if;
      old_elem := old.plans -> j;
      if nullif(old_elem->>'entryId', '') is null
         and old_elem->>'planId' is not distinct from new_elem->>'planId'
         and coalesce(old_elem->>'paymentIntentId', old_elem->>'cashReceiptKey', '')
             is not distinct from coalesce(new_elem->>'paymentIntentId', new_elem->>'cashReceiptKey', '') then
        hits := hits + 1;
        best := j;
      end if;
    end loop;
    if hits = 1 then
      pair[i + 1] := best;
      claimed[best + 1] := true;
    end if;
  end loop;

  for i in 0 .. new_n - 1 loop
    if pair[i + 1] < 0 then
      continue;
    end if;
    new_elem := new.plans -> i;
    old_elem := old.plans -> pair[i + 1];
    if old_elem->>'maxSessionsOverride' is not distinct from new_elem->>'maxSessionsOverride'
       and old_elem->>'maxSessionsOverrideMonth' is not distinct from new_elem->>'maxSessionsOverrideMonth' then
      continue;
    end if;
    select data->>'kind' into plan_kind
    from public.membership_plans
    where id = new_elem->>'planId';
    if plan_kind is distinct from 'package' then
      continue;
    end if;
    select count(*) > 1 into rebuy
    from jsonb_array_elements(new.plans) e
    where e->>'planId' = new_elem->>'planId';
    if rebuy then
      raise exception 'Update the app to edit remaining sessions on a rebought package.';
    end if;
  end loop;
  return new;
end;
$$;

revoke all on function public.guard_plan_session_override() from public, anon, authenticated;

drop trigger if exists guard_plan_session_override on public.clients;
create trigger guard_plan_session_override
  before update of plans on public.clients
  for each row
  execute function public.guard_plan_session_override();

-- Live dismiss_package_renewal conflicts on the old notice key. Keep its
-- body and point the conflict at the purchase-scoped key.
drop function if exists public.dismiss_package_renewal(text, date, text);

create or replace function public.dismiss_package_renewal(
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
  lose boolean;
  offer jsonb;
  pct int := 5;
begin
  if me is null then
    raise exception 'Not signed in.';
  end if;
  if p_kind not in ('package_discount', 'package_full') then
    raise exception 'Unknown reminder.';
  end if;
  if p_plan is null or btrim(p_plan) = '' or p_start is null then
    raise exception 'That package was not found.';
  end if;
  lose := p_kind = 'package_discount';

  select data -> 'packageRenewal' into offer
    from public.platform_settings
    where id = 'global';
  if offer is not null
     and jsonb_typeof(offer) = 'object'
     and jsonb_typeof(offer -> 'percent') = 'number' then
    pct := trunc((offer ->> 'percent')::numeric)::int;
    if pct < 1 or pct > 50 then
      pct := 5;
    end if;
  end if;

  -- One purchase only. A blank entry_key is a legacy notice and matches
  -- only when this plan and start date belong to a single purchase.
  update public.client_notices
     set dismissed_at = now(),
         forfeited = client_notices.forfeited or lose
   where client_id = me
     and plan_id = p_plan
     and enrollment_start = p_start
     and kind = p_kind
     and (
       (nullif(p_entry_key, '') is not null and entry_key = p_entry_key)
       or (
         entry_key = ''
         and (
           select count(*)
           from public.clients c
           cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
           where c.profile_id = me
             and e->>'planId' = p_plan
             and left(coalesce(e->>'startDate', ''), 10) = p_start::text
         ) = 1
       )
       or (
         nullif(p_entry_key, '') is null
         and entry_key = coalesce((
           select public.package_entry_match_key(e, (ord - 1)::int)
           from public.clients c
           cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
           where c.profile_id = me
             and e->>'planId' = p_plan
             and coalesce(e->>'status', '') = 'active'
             and left(coalesce(e->>'startDate', ''), 10) = p_start::text
           order by ord
           limit 1
         ), '')
         and (
           select count(*)
           from public.clients c
           cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
           where c.profile_id = me
             and e->>'planId' = p_plan
             and coalesce(e->>'status', '') = 'active'
             and left(coalesce(e->>'startDate', ''), 10) = p_start::text
         ) = 1
       )
     );

  -- A notice for an ended purchase, or an older notice with no key, may
  -- not match the active-purchase rule above. Dismiss those rows in place.
  -- Calling dismiss again leaves them dismissed.
  if not found then
    update public.client_notices
       set dismissed_at = coalesce(dismissed_at, now()),
           forfeited = client_notices.forfeited or lose
     where client_id = me
       and plan_id = p_plan
       and enrollment_start = p_start
       and kind = p_kind
       and (
         (nullif(p_entry_key, '') is not null and entry_key = p_entry_key)
         or (
           entry_key = ''
           and (
             select count(*)
             from public.clients c
             cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
             where c.profile_id = me
               and e->>'planId' = p_plan
               and left(coalesce(e->>'startDate', ''), 10) = p_start::text
           ) <= 1
         )
         or (
           entry_key <> ''
           and not exists (
             select 1
             from public.clients c
             cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
             where c.profile_id = me
               and coalesce(e->>'status', '') = 'active'
               and public.package_entry_match_key(e, (ord - 1)::int) = client_notices.entry_key
           )
           and (nullif(p_entry_key, '') is null or entry_key = p_entry_key)
         )
       );
  end if;

  if not found and not exists (
    select 1 from public.client_notices
    where client_id = me and plan_id = p_plan and enrollment_start = p_start and kind = p_kind
  ) then
    insert into public.client_notices (
      client_id, kind, plan_id, enrollment_start, entry_key, title, body, forfeited, dismissed_at
    ) values (
      me,
      p_kind,
      p_plan,
      p_start,
      coalesce(nullif(p_entry_key, ''), (
        select public.package_entry_match_key(e, (ord - 1)::int)
        from public.clients c
        cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
        where c.profile_id = me
          and e->>'planId' = p_plan
          and coalesce(e->>'status', '') = 'active'
          and left(coalesce(e->>'startDate', ''), 10) = p_start::text
        order by ord
        limit 1
      ), ''),
      case when lose then 'Renew now at ' || pct::text || '% off' else 'Renew now' end,
      case when lose
        then 'The ' || pct::text || '% renewal discount on this package has been given up.'
        else 'Renewal reminder closed.'
      end,
      lose,
      now()
    );
  end if;
end;
$$;

revoke all on function public.dismiss_package_renewal(text, date, text, text) from public, anon;
grant execute on function public.dismiss_package_renewal(text, date, text, text) to authenticated, service_role;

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

create or replace function public.client_has_other_sessions(p_client uuid, p_entry_key text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1
    from public.session_entry_counts(p_client) c
    where c.entry_key is distinct from p_entry_key
      and (c.sessions_left is null or c.sessions_left > 0)
  );
$$;

revoke all on function public.client_has_other_sessions(uuid, text) from public, anon, authenticated;
grant execute on function public.client_has_other_sessions(uuid, text) to service_role;

-- After a used-up package ends, keep membership_plan_id on a plan the
-- client still holds. Prefer sync_primary_membership when that function
-- is already in the database. Otherwise promote the newest active entry
-- that still has sessions, matching cancelMembershipEntry.

select public.backfill_package_booking_entries();

do $$
declare
  existing bigint;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    select jobid into existing from cron.job where jobname = 'repair-package-booking-entries';
    if existing is null then
      perform cron.schedule(
        'repair-package-booking-entries',
        '17 * * * *',
        $cron$select public.repair_package_booking_entries();$cron$
      );
    end if;
  end if;
end $$;


-- Purchase identity folded into counting. This file does not rewrite
-- clients.plans. Legacy rows keep the keys deployed cancel functions
-- already resolve. Stable ids for rows without entryId live in
-- purchase_identities.

alter table public.package_booking_entries
  add column if not exists attribution text not null default 'counted';
alter table public.package_booking_entries
  drop constraint if exists package_booking_entries_attribution_check;
alter table public.package_booking_entries
  add constraint package_booking_entries_attribution_check
  check (attribution in ('counted', 'preserved_historical'));

alter table public.package_renewal_charges
  add column if not exists entry_key text not null default '';
drop index if exists public.package_renewal_one_success;
create unique index if not exists package_renewal_one_success
  on public.package_renewal_charges (client_id, plan_id, enrollment_start, entry_key)
  where status = 'succeeded';

create table if not exists public.purchase_identities (
  purchase_id text primary key,
  client_id uuid not null references public.profiles (id) on delete cascade,
  plan_id text not null,
  start_date date,
  payment_ref text not null default '',
  entry_index integer not null,
  created_at timestamptz not null default now()
);
create index if not exists purchase_identities_client
  on public.purchase_identities (client_id, plan_id, start_date);
alter table public.purchase_identities enable row level security;
revoke all on table public.purchase_identities from public, anon, authenticated;
grant select on table public.purchase_identities to authenticated;
grant all on table public.purchase_identities to service_role;
drop policy if exists purchase_identities_own_or_staff on public.purchase_identities;
create policy purchase_identities_own_or_staff
  on public.purchase_identities for select to authenticated
  using (client_id = (select auth.uid()) or public.is_owner() or public.is_coach());

create table if not exists public.package_purchase_archive (
  archived_at timestamptz not null default now(),
  kind text not null,
  payload jsonb not null
);
alter table public.package_purchase_archive enable row level security;
revoke all on table public.package_purchase_archive from public, anon, authenticated;
grant all on table public.package_purchase_archive to service_role;

create or replace function public.purchase_fingerprint(p_entry jsonb, p_index integer)
returns text
language sql
immutable
set search_path to 'public'
as $$
  select coalesce(p_entry->>'planId', '') || '|' ||
         left(coalesce(p_entry->>'startDate', ''), 10) || '|' ||
         coalesce(nullif(p_entry->>'paymentIntentId', ''), nullif(p_entry->>'cashReceiptKey', ''), nullif(p_entry->>'subscriptionId', ''), '') || '|' ||
         coalesce(p_index, 0)::text;
$$;

create or replace function public.sync_purchase_identities(p_client uuid)
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_plans jsonb;
  elem jsonb;
  i integer;
  n integer;
  pid text;
  added integer := 0;
begin
  select c.plans into v_plans from public.clients c where c.profile_id = p_client for update;
  if v_plans is null or jsonb_typeof(v_plans) <> 'array' then
    return 0;
  end if;
  n := jsonb_array_length(v_plans);
  for i in 0 .. n - 1 loop
    elem := v_plans -> i;
    pid := nullif(btrim(coalesce(elem->>'entryId', '')), '');
    if pid is null then
      select purchase_id into pid
      from public.purchase_identities
      where client_id = p_client
        and plan_id = coalesce(elem->>'planId', '')
        and start_date is not distinct from case when coalesce(elem->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then left(elem->>'startDate', 10)::date end
        and payment_ref = coalesce(nullif(elem->>'paymentIntentId', ''), nullif(elem->>'cashReceiptKey', ''), nullif(elem->>'subscriptionId', ''), '')
        and entry_index = i;
      if pid is null then
        pid := 'sid:' || p_client::text || ':' || public.purchase_fingerprint(elem, i);
        insert into public.purchase_identities (purchase_id, client_id, plan_id, start_date, payment_ref, entry_index)
        values (
          pid, p_client, coalesce(elem->>'planId', ''),
          case when coalesce(elem->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then left(elem->>'startDate', 10)::date end,
          coalesce(nullif(elem->>'paymentIntentId', ''), nullif(elem->>'cashReceiptKey', ''), nullif(elem->>'subscriptionId', ''), ''),
          i
        )
        on conflict (purchase_id) do update set entry_index = excluded.entry_index;
        added := added + 1;
      else
        update public.purchase_identities set entry_index = i where purchase_id = pid;
      end if;
    end if;
  end loop;
  return added;
end;
$$;

revoke all on function public.sync_purchase_identities(uuid) from public, anon, authenticated;
grant execute on function public.sync_purchase_identities(uuid) to service_role;

do $$
declare
  client_id uuid;
begin
  for client_id in select profile_id from public.clients loop
    perform public.sync_purchase_identities(client_id);
  end loop;
end $$;

create or replace function public.resolve_purchase_index(p_plans jsonb, p_key text)
returns integer
language plpgsql
immutable
set search_path to 'public'
as $$
declare
  elem jsonb;
  i integer;
  n integer;
  hits integer := 0;
  found integer;
  payment text;
  start_text text;
begin
  if p_key is null or btrim(p_key) = '' or p_plans is null or jsonb_typeof(p_plans) <> 'array' then
    return null;
  end if;
  n := jsonb_array_length(p_plans);
  for i in 0 .. n - 1 loop
    elem := p_plans -> i;
    payment := coalesce(nullif(elem->>'paymentIntentId', ''), nullif(elem->>'cashReceiptKey', ''), '');
    start_text := coalesce(elem->>'startDate', '');
    if btrim(coalesce(elem->>'entryId', '')) = p_key
       or public.package_entry_match_key(elem, i) = p_key
       or p_key = 'legacy:' || coalesce(elem->>'planId', '') || ':' || start_text || ':' || payment || ':' || i::text
       or p_key = 'legacy:' || coalesce(elem->>'planId', '') || ':' || left(start_text, 10) || ':' || payment || ':' || i::text then
      hits := hits + 1;
      found := i;
    end if;
  end loop;
  if hits = 1 then
    return found;
  end if;
  return null;
end;
$$;

-- Side-table ids are resolved with the client row, because the plans JSON
-- itself is left unchanged.
create or replace function public.resolve_client_purchase_index(p_client uuid, p_key text)
returns integer
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_plans jsonb;
  idx integer;
  ident public.purchase_identities%rowtype;
begin
  select plans into v_plans from public.clients where profile_id = p_client;
  idx := public.resolve_purchase_index(v_plans, p_key);
  if idx is not null then
    return idx;
  end if;
  select * into ident from public.purchase_identities where purchase_id = p_key and client_id = p_client;
  if not found then
    return null;
  end if;
  if ident.entry_index >= 0
     and ident.entry_index < jsonb_array_length(coalesce(v_plans, '[]'::jsonb))
     and coalesce(v_plans -> ident.entry_index ->> 'planId', '') = ident.plan_id then
    return ident.entry_index;
  end if;
  return null;
end;
$$;

revoke all on function public.resolve_purchase_index(jsonb, text) from public, anon, authenticated;
grant execute on function public.resolve_purchase_index(jsonb, text) to service_role;
revoke all on function public.resolve_client_purchase_index(uuid, text) from public, anon, authenticated;
grant execute on function public.resolve_client_purchase_index(uuid, text) to service_role;

create or replace function public.purchase_subscription_id(p_client uuid, p_key text)
returns text
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_plans jsonb;
  slot_plan text;
  slot_sub text;
  idx integer;
  entry jsonb;
  entry_sub text;
  owner_count integer;
begin
  select c.plans, c.membership_plan_id, c.stripe_subscription_id
    into v_plans, slot_plan, slot_sub
  from public.clients c where c.profile_id = p_client;
  idx := public.resolve_client_purchase_index(p_client, p_key);
  if idx is null then
    return null;
  end if;
  entry := v_plans -> idx;
  entry_sub := nullif(btrim(coalesce(entry->>'subscriptionId', '')), '');
  if entry_sub is not null then
    return entry_sub;
  end if;
  if slot_sub is null then
    return null;
  end if;
  select count(*) into owner_count
  from jsonb_array_elements(coalesce(v_plans, '[]'::jsonb)) other
  where other->>'subscriptionId' = slot_sub;
  if owner_count > 0 then
    return null;
  end if;
  -- Slot subscription with no entry owner belongs to the one active
  -- membership that occupies the billing slot.
  if entry->>'planId' is not distinct from slot_plan
     and coalesce(entry->>'status', '') = 'active'
     and exists (
       select 1 from public.membership_plans mp
       where mp.id = slot_plan and coalesce(mp.data->>'kind', '') = 'membership'
     )
     and (
       select count(*) from jsonb_array_elements(v_plans) other
       where other->>'planId' = slot_plan and coalesce(other->>'status', '') = 'active'
     ) = 1 then
    return slot_sub;
  end if;
  -- The billed membership can sit beside a package in the display slot.
  -- If no entry owns the slot subscription, the one active purchase with
  -- no subscription of its own is that membership.
  if coalesce(entry->>'status', '') = 'active'
     and (
       select count(*) from jsonb_array_elements(v_plans) other
       where coalesce(other->>'status', '') = 'active'
         and coalesce(other->>'planId', '') <> ''
         and nullif(btrim(coalesce(other->>'subscriptionId', '')), '') is null
     ) = 1 then
    return slot_sub;
  end if;
  return null;
end;
$$;

revoke all on function public.purchase_subscription_id(uuid, text) from public, anon, authenticated;
grant execute on function public.purchase_subscription_id(uuid, text) to authenticated, service_role;

create or replace function public.patch_plan_entry(
  p_client uuid, p_key text, p_patch jsonb, p_remove text[] default '{}'::text[]
) returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_plans jsonb;
  idx integer;
  elem jsonb;
  next_plans jsonb := '[]'::jsonb;
  i integer;
  n integer;
  drop_key text;
begin
  if auth.role() is distinct from 'service_role'
     and session_user not in ('postgres', 'supabase_admin')
     and not public.is_owner()
     and not public.has_coach_permission(auth.uid(), 'edit_plans') then
    raise exception 'Not allowed.';
  end if;
  select c.plans into v_plans from public.clients c where c.profile_id = p_client for update;
  if v_plans is null then
    raise exception 'Client not found.';
  end if;
  idx := public.resolve_client_purchase_index(p_client, p_key);
  if idx is null then
    raise exception 'That purchase was not found.';
  end if;
  n := jsonb_array_length(v_plans);
  for i in 0 .. n - 1 loop
    elem := v_plans -> i;
    if i = idx then
      if p_patch is not null then
        elem := elem || p_patch;
      end if;
      if p_remove is not null then
        foreach drop_key in array p_remove loop
          elem := elem - drop_key;
        end loop;
      end if;
    end if;
    next_plans := next_plans || jsonb_build_array(elem);
  end loop;
  update public.clients set plans = next_plans where profile_id = p_client;
  perform public.sync_purchase_identities(p_client);
  return next_plans -> idx;
end;
$$;

revoke all on function public.patch_plan_entry(uuid, text, jsonb, text[]) from public, anon, authenticated;
grant execute on function public.patch_plan_entry(uuid, text, jsonb, text[]) to authenticated, service_role;

create or replace function public.append_plan_entry(p_client uuid, p_entry jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_plans jsonb;
  entry jsonb := coalesce(p_entry, '{}'::jsonb);
begin
  if auth.role() is distinct from 'service_role'
     and session_user not in ('postgres', 'supabase_admin') then
    raise exception 'Not allowed.';
  end if;
  if nullif(btrim(coalesce(entry->>'entryId', '')), '') is null then
    entry := entry || jsonb_build_object('entryId', gen_random_uuid()::text);
  end if;
  select c.plans into v_plans from public.clients c where c.profile_id = p_client for update;
  if v_plans is null or jsonb_typeof(v_plans) <> 'array' then
    v_plans := '[]'::jsonb;
  end if;
  v_plans := v_plans || jsonb_build_array(entry);
  update public.clients set plans = v_plans where profile_id = p_client;
  perform public.sync_purchase_identities(p_client);
  return entry;
end;
$$;

revoke all on function public.append_plan_entry(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.append_plan_entry(uuid, jsonb) to service_role;

create or replace function public.replace_client_plans_locked(
  p_client uuid, p_expected jsonb, p_next jsonb, p_slot jsonb default null
) returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_plans jsonb;
  unknown_keys text;
begin
  if auth.role() is distinct from 'service_role'
     and session_user not in ('postgres', 'supabase_admin')
     and not public.is_owner()
     and not public.has_coach_permission(auth.uid(), 'edit_plans') then
    raise exception 'Not allowed.';
  end if;
  select c.plans into v_plans from public.clients c where c.profile_id = p_client for update;
  if v_plans is distinct from p_expected then
    raise exception 'Plans changed. Read them again.';
  end if;
  -- Every key a caller puts in p_slot is applied. An absent key leaves the
  -- column alone. An explicit null clears it. Anything else is refused.
  if p_slot is not null and jsonb_typeof(p_slot) = 'object' then
    select string_agg(key, ', ' order by key) into unknown_keys
    from jsonb_object_keys(p_slot) as key
    where key not in (
      'membership_plan_id',
      'stripe_subscription_id',
      'stripe_customer_id',
      'membership_cancels_at',
      'pending_plan_id',
      'pending_plan_effective_at',
      'stripe_schedule_id',
      'billing_anchor_day',
      'session_count_override',
      'session_count_override_month'
    );
    if unknown_keys is not null then
      raise exception 'Unknown plans slot key: %', unknown_keys;
    end if;
  elsif p_slot is not null then
    raise exception 'Unknown plans slot key: p_slot must be an object';
  end if;
  update public.clients
     set plans = p_next,
         membership_plan_id = case
           when p_slot ? 'membership_plan_id' then nullif(p_slot->>'membership_plan_id', '')
           else membership_plan_id
         end,
         stripe_subscription_id = case
           when p_slot ? 'stripe_subscription_id' then nullif(p_slot->>'stripe_subscription_id', '')
           else stripe_subscription_id
         end,
         stripe_customer_id = case
           when p_slot ? 'stripe_customer_id' then nullif(p_slot->>'stripe_customer_id', '')
           else stripe_customer_id
         end,
         membership_cancels_at = case
           when p_slot ? 'membership_cancels_at' then nullif(p_slot->>'membership_cancels_at', '')::date
           else membership_cancels_at
         end,
         pending_plan_id = case
           when p_slot ? 'pending_plan_id' then nullif(p_slot->>'pending_plan_id', '')
           else pending_plan_id
         end,
         pending_plan_effective_at = case
           when p_slot ? 'pending_plan_effective_at' then nullif(p_slot->>'pending_plan_effective_at', '')::date
           else pending_plan_effective_at
         end,
         stripe_schedule_id = case
           when p_slot ? 'stripe_schedule_id' then nullif(p_slot->>'stripe_schedule_id', '')
           else stripe_schedule_id
         end,
         billing_anchor_day = case
           when p_slot ? 'billing_anchor_day' then nullif(p_slot->>'billing_anchor_day', '')::integer
           else billing_anchor_day
         end,
         session_count_override = case
           when p_slot ? 'session_count_override' then nullif(p_slot->>'session_count_override', '')::integer
           else session_count_override
         end,
         session_count_override_month = case
           when p_slot ? 'session_count_override_month' then nullif(p_slot->>'session_count_override_month', '')
           else session_count_override_month
         end
   where profile_id = p_client;
  perform public.sync_purchase_identities(p_client);
  return p_next;
end;
$$;

revoke all on function public.replace_client_plans_locked(uuid, jsonb, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.replace_client_plans_locked(uuid, jsonb, jsonb, jsonb) to authenticated, service_role;

update public.package_booking_entries a
   set attribution = 'preserved_historical'
  from public.bookings b
 where a.booking_id = b.id
   and a.entry_start is not null
   and b.date is not null
   and b.date < a.entry_start;

create or replace function public.package_booking_reconciliation(p_client uuid default null)
returns table (
  client_id uuid, plan_id text, entry_key text, booking_id uuid, booking_date date,
  entry_start date, attribution text, attendance_status text, cancelled boolean
)
language sql
stable
security definer
set search_path to 'public'
as $$
  select a.client_id, a.plan_id, a.entry_key, a.booking_id, b.date, a.entry_start,
         a.attribution, b.attendance_status, b.cancelled_at is not null
  from public.package_booking_entries a
  join public.bookings b on b.id = a.booking_id
  where p_client is null or a.client_id = p_client;
$$;

revoke all on function public.package_booking_reconciliation(uuid) from public, anon, authenticated;
grant execute on function public.package_booking_reconciliation(uuid) to service_role;

create or replace function public.client_has_other_sessions(p_client uuid, p_entry_key text)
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

create or replace function public.set_entry_sessions_remaining(
  p_client uuid, p_entry_key text, p_remaining integer
) returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_plans jsonb;
  idx integer;
  used_n integer;
  held jsonb;
begin
  if auth.uid() is null or not (public.is_owner() or public.has_coach_permission(auth.uid(), 'edit_plans')) then
    raise exception 'Not allowed.';
  end if;
  if p_remaining is not null and p_remaining < 0 then
    raise exception 'Remaining sessions cannot be negative.';
  end if;
  perform public.repair_package_booking_entries();
  select c.plans into v_plans from public.clients c where c.profile_id = p_client for update;
  idx := public.resolve_client_purchase_index(p_client, p_entry_key);
  if idx is null then
    raise exception 'Purchase not found.';
  end if;
  held := v_plans -> idx;
  if not exists (
    select 1 from public.membership_plans mp
    where mp.id = held->>'planId' and coalesce(mp.data->>'kind', '') = 'package'
  ) then
    raise exception 'Remaining sessions on a membership are saved with the plan.';
  end if;
  select used into used_n
  from public.session_entry_counts(p_client)
  where entry_key = public.package_entry_match_key(held, idx);
  if used_n is null then
    raise exception 'No session count for that purchase.';
  end if;
  insert into public.session_remaining_rpc_guard (txid, client_id)
  values (txid_current(), p_client) on conflict do nothing;
  if p_remaining is null then
    perform public.patch_plan_entry(p_client, public.package_entry_match_key(held, idx), null, array['maxSessionsOverride', 'maxSessionsOverrideMonth']);
  else
    perform public.patch_plan_entry(p_client, public.package_entry_match_key(held, idx), jsonb_build_object('maxSessionsOverride', p_remaining + used_n), '{}'::text[]);
  end if;
  delete from public.session_remaining_rpc_guard where txid = txid_current() and client_id = p_client;
end;
$$;

revoke all on function public.set_entry_sessions_remaining(uuid, text, integer) from public, anon, authenticated;
grant execute on function public.set_entry_sessions_remaining(uuid, text, integer) to authenticated, service_role;

create or replace function public.dismiss_package_renewal(
  p_plan text, p_start date, p_kind text, p_entry_key text default null
) returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  me uuid := auth.uid();
  lose boolean;
  offer jsonb;
  pct int := 5;
  v_plans jsonb;
  idx integer;
  resolved text;
  matches integer;
begin
  if me is null then raise exception 'Not signed in.'; end if;
  if p_kind not in ('package_discount', 'package_full') then raise exception 'Unknown reminder.'; end if;
  if p_plan is null or btrim(p_plan) = '' or p_start is null then raise exception 'That package was not found.'; end if;
  lose := p_kind = 'package_discount';
  select data -> 'packageRenewal' into offer from public.platform_settings where id = 'global';
  if offer is not null and jsonb_typeof(offer) = 'object' and jsonb_typeof(offer -> 'percent') = 'number' then
    pct := trunc((offer ->> 'percent')::numeric)::int;
    if pct < 1 or pct > 50 then pct := 5; end if;
  end if;
  select plans into v_plans from public.clients where profile_id = me;
  if nullif(p_entry_key, '') is not null then
    idx := public.resolve_client_purchase_index(me, p_entry_key);
    if idx is null then raise exception 'That purchase was not found.'; end if;
    resolved := public.package_entry_match_key(v_plans -> idx, idx);
  else
    select count(*) into matches
    from jsonb_array_elements(coalesce(v_plans, '[]'::jsonb)) e
    where e->>'planId' = p_plan and left(coalesce(e->>'startDate', ''), 10) = p_start::text;
    if matches <> 1 then raise exception 'Update the app to close this reminder.'; end if;
    select public.package_entry_match_key(e, (ord - 1)::int) into resolved
    from jsonb_array_elements(coalesce(v_plans, '[]'::jsonb)) with ordinality as t(e, ord)
    where e->>'planId' = p_plan and left(coalesce(e->>'startDate', ''), 10) = p_start::text;
  end if;
  update public.client_notices
     set dismissed_at = now(), forfeited = client_notices.forfeited or lose
   where client_id = me and plan_id = p_plan and enrollment_start = p_start and kind = p_kind and entry_key = resolved;
  if not found then
    insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body, forfeited, dismissed_at)
    values (
      me, p_kind, p_plan, p_start, resolved,
      case when lose then 'Renew now at ' || pct::text || '% off' else 'Renew now' end,
      case when lose then 'The ' || pct::text || '% renewal discount on this package has been given up.' else 'Renewal reminder closed.' end,
      lose, now()
    );
  end if;
end;
$$;

revoke all on function public.dismiss_package_renewal(text, date, text, text) from public, anon;
grant execute on function public.dismiss_package_renewal(text, date, text, text) to authenticated, service_role;


create or replace function public.expire_due_packages()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  today date := (timezone('America/Los_Angeles', now()))::date;
  client_row record;
  elem jsonb;
  next_plans jsonb;
  plan jsonb;
  kind text;
  ends date;
  start_on date;
  left_n integer;
  before_n integer;
  plan_name text;
  client_name text;
  changed integer := 0;
  i integer;
  n integer;
begin
  for client_row in
    select c.profile_id, c.plans, coalesce(p.name, 'Client') as client_name
    from public.clients c
    join public.profiles p on p.id = c.profile_id
  loop
    perform 1 from public.clients locked where locked.profile_id = client_row.profile_id for update;
    select locked.plans into client_row.plans from public.clients locked where locked.profile_id = client_row.profile_id;
    if jsonb_typeof(coalesce(client_row.plans, '[]'::jsonb)) <> 'array' then
      continue;
    end if;
    next_plans := '[]'::jsonb;
    n := jsonb_array_length(client_row.plans);
    for i in 0 .. n - 1 loop
      elem := client_row.plans -> i;
      if coalesce(elem->>'status', '') <> 'active' then
        next_plans := next_plans || jsonb_build_array(elem);
        continue;
      end if;
      if coalesce(elem->>'endsAt', '') !~ '^\d{4}-\d{2}-\d{2}' then
        next_plans := next_plans || jsonb_build_array(elem);
        continue;
      end if;
      ends := left(elem->>'endsAt', 10)::date;
      if ends >= today then
        next_plans := next_plans || jsonb_build_array(elem);
        continue;
      end if;
      select data into plan from public.membership_plans where id = elem->>'planId';
      kind := coalesce(plan->>'kind', '');
      -- Only packages. A membership, a paused membership, and a program stay.
      if kind is distinct from 'package' then
        next_plans := next_plans || jsonb_build_array(elem);
        continue;
      end if;
      if coalesce(elem->>'startDate', '') !~ '^\d{4}-\d{2}-\d{2}' then
        next_plans := next_plans || jsonb_build_array(elem);
        continue;
      end if;
      start_on := left(elem->>'startDate', 10)::date;
      left_n := public.package_expiry_sessions_left(client_row.profile_id, elem->>'planId', elem);
      before_n := coalesce(
        nullif(elem->>'maxSessionsOverride', '')::integer,
        nullif(plan->>'maxSessions', '')::integer,
        0
      ) + coalesce(nullif(elem->>'rolloverSessions', '')::integer, 0);
      plan_name := coalesce(nullif(plan->>'name', ''), 'package');
      client_name := client_row.client_name;
      elem := elem || jsonb_build_object(
        'status', 'expired',
        'expiredAt', to_char(today, 'YYYY-MM-DD'),
        'sessionsRemainingAtExpiry', left_n,
        'maxSessionsOverrideBeforeExpiry', before_n,
        'maxSessionsOverride', 0
      );
      next_plans := next_plans || jsonb_build_array(elem);
      insert into public.package_expiry_outbox (
        client_id, plan_id, enrollment_start, plan_name, client_name, expired_on, sessions_remaining
      ) values (
        client_row.profile_id, elem->>'planId', start_on, plan_name, client_name, ends, left_n
      )
      on conflict (client_id, plan_id, enrollment_start) do nothing;
      if to_regclass('public.package_end_schedules') is not null then
        update public.package_end_schedules
           set cancelled_at = coalesce(cancelled_at, now())
         where client_id = client_row.profile_id
           and plan_id = elem->>'planId'
           and enrollment_start = start_on
           and ended_at is null;
      end if;
      changed := changed + 1;
    end loop;
    if next_plans is distinct from client_row.plans then
      update public.clients set plans = next_plans
       where profile_id = client_row.profile_id
         and plans is not distinct from client_row.plans;
    end if;
  end loop;
  return changed;
end;
$$;


revoke all on function public.expire_due_packages() from public, anon, authenticated;
grant execute on function public.expire_due_packages() to service_role;

-- Calendar expiry and warnings count the named purchase, not every
-- booking on the plan.
create or replace function public.package_expiry_sessions_left(p_client uuid, p_plan text, p_elem jsonb)
returns integer
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  plan jsonb;
  allowance integer;
  consumed integer;
  left_n integer;
  idx integer;
begin
  if to_regprocedure('public.session_entry_counts(uuid)') is not null then
    select c.entry_index into idx
    from public.session_entry_counts(p_client) c
    where c.plan_id = p_plan
      and (
        (nullif(p_elem->>'entryId', '') is not null and c.entry_key = p_elem->>'entryId')
        or (
          nullif(p_elem->>'entryId', '') is null
          and c.enrollment_start is not distinct from case
            when coalesce(p_elem->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}'
            then left(p_elem->>'startDate', 10)::date
          end
        )
      )
    order by c.entry_index
    limit 1;
    if idx is not null then
      select c.sessions_left into left_n
      from public.session_entry_counts(p_client) c
      where c.entry_index = idx;
      return coalesce(left_n, 0);
    end if;
  end if;
  select data into plan from public.membership_plans where id = p_plan;
  allowance := coalesce(
    nullif(p_elem->>'maxSessionsOverride', '')::integer,
    nullif(plan->>'maxSessions', '')::integer,
    0
  ) + coalesce(nullif(p_elem->>'rolloverSessions', '')::integer, 0);
  consumed := public.sessions_consumed(p_client, p_plan);
  return greatest(allowance - coalesce(consumed, 0), 0);
end;
$$;

revoke all on function public.package_expiry_sessions_left(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function public.package_expiry_sessions_left(uuid, text, jsonb) to service_role;

-- A reapply puts back purchase notices that rollback archived.
insert into public.client_notices
select restored.*
from public.package_purchase_archive a
cross join lateral jsonb_populate_record(null::public.client_notices, a.payload) restored
where a.kind = 'client_notices'
  and restored.id is not null
  and not exists (select 1 from public.client_notices n where n.id = restored.id);

notify pgrst, 'reload schema';
