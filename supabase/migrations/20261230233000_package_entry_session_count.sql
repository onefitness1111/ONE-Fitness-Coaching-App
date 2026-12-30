-- Count each package booking against exactly one purchase.
--
-- Do not apply this to the live database until the owner says so.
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
-- This file does not update clients.plans, so it does not fire client
-- row triggers. Nothing here rewrites maxSessionsOverride.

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

-- Go-live backfill. One active purchase keeps every booking the live count
-- already charges to that plan, including sessions from before a replace.
-- Two active purchases split by the same room rule used afterwards.
create or replace function public.backfill_package_booking_entries()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  n integer := 0;
  active_n integer;
  only_key text;
  only_id text;
  only_start date;
begin
  for r in
    select b.id, b.client_id, b.plan_id
    from public.bookings b
    join public.membership_plans mp on mp.id = b.plan_id
    where coalesce(mp.data->>'kind', '') = 'package'
      and b.plan_id not like 'single:%'
    order by b.client_id, b.date, b.slot_min, b.id
  loop
    if exists (select 1 from public.package_booking_entries where booking_id = r.id) then
      continue;
    end if;
    select count(*) into active_n
    from public.clients c
    cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
    where c.profile_id = r.client_id
      and e->>'planId' = r.plan_id
      and coalesce(e->>'status', '') = 'active';
    if active_n = 1 then
      select public.package_entry_match_key(e, (ord - 1)::int),
             nullif(e->>'entryId', ''),
             case when coalesce(e->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then left(e->>'startDate', 10)::date end
        into only_key, only_id, only_start
      from public.clients c
      cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
      where c.profile_id = r.client_id
        and e->>'planId' = r.plan_id
        and coalesce(e->>'status', '') = 'active'
      limit 1;
      insert into public.package_booking_entries (booking_id, client_id, plan_id, entry_key, entry_id, entry_start)
      values (r.id, r.client_id, r.plan_id, only_key, only_id, only_start)
      on conflict (booking_id) do nothing;
    else
      perform public.assign_package_booking(r.id);
    end if;
    n := n + 1;
  end loop;
  return n;
end;
$$;

revoke all on function public.backfill_package_booking_entries() from public, anon, authenticated;
grant execute on function public.backfill_package_booking_entries() to service_role;

create or replace function public.trg_assign_package_booking()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  perform public.assign_package_booking(new.id);
  return null;
end;
$$;

revoke all on function public.trg_assign_package_booking() from public, anon, authenticated;

drop trigger if exists trg_assign_package_booking on public.bookings;
create trigger trg_assign_package_booking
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
          and a.entry_start = case when coalesce(e->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then left(e->>'startDate', 10)::date end
          and (
            select count(*)
            from jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) x
            where x->>'planId' = p_plan and coalesce(x->>'status', '') = 'active'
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
begin
  if new.plans is null or jsonb_typeof(new.plans) <> 'array' then
    return new;
  end if;
  for incoming in select value from jsonb_array_elements(new.plans)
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
    if prior is null or coalesce(prior->>'startDate', '') is distinct from coalesce(incoming->>'startDate', '') then
      update public.client_notices
         set dismissed_at = now()
       where client_id = new.profile_id
         and plan_id = incoming->>'planId'
         and client_notices.kind in ('package_full', 'package_discount', 'package_used_up')
         and dismissed_at is null
         and enrollment_start is distinct from case when coalesce(incoming->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then left(incoming->>'startDate', 10)::date end;
    end if;
  end loop;
  return new;
end;
$$;

revoke all on function public.dismiss_prior_package_renewal_notices() from public, anon, authenticated;

drop trigger if exists dismiss_prior_package_renewal_notices on public.clients;
create trigger dismiss_prior_package_renewal_notices
  after insert or update of plans on public.clients
  for each row
  execute function public.dismiss_prior_package_renewal_notices();

select public.backfill_package_booking_entries();

notify pgrst, 'reload schema';
