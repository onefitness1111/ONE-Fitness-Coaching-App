-- Purchase identity, locked plan writes, and the audit fixes for PR #268.
--
-- Apply after 20261230190000_package_entry_session_count.sql and before
-- turning on the primary switch, session alerts, or 48-hour removal.
-- Do not apply this to the live database until the owner says so.
--
-- Every purchase gets a stable entryId. Legacy keys from installed apps
-- are accepted only when they match exactly one purchase. Plan writes
-- from jobs lock the client row and change only the named entry.
-- Billing identity stays on the purchase that owns the subscription.
-- A client with a live Stripe subscription is not auto-switched.
-- Pre-start bookings stay on the purchase that currently holds them and
-- are marked preserved historical attribution. Current balances stay.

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

alter table public.session_feature_flags
  add column if not exists package_end_removal_enabled boolean not null default false;
alter table public.session_feature_flags
  add column if not exists functions_base_url text;

create table if not exists public.package_purchase_archive (
  archived_at timestamptz not null default now(),
  kind text not null,
  payload jsonb not null
);
alter table public.package_purchase_archive enable row level security;
revoke all on table public.package_purchase_archive from public, anon, authenticated;
grant all on table public.package_purchase_archive to service_role;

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

-- Stable id for a legacy row. Re-running the migration leaves an id that
-- is already stored.
create or replace function public.backfill_plan_entry_ids()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r record;
  next jsonb;
  elem jsonb;
  ord integer;
  n integer := 0;
  changed boolean;
begin
  for r in
    select c.profile_id, c.plans
    from public.clients c
    where c.plans is not null and jsonb_typeof(c.plans) = 'array'
    for update
  loop
    next := '[]'::jsonb;
    changed := false;
    for elem, ord in
      select value, ordinality
      from jsonb_array_elements(r.plans) with ordinality
    loop
      if nullif(btrim(coalesce(elem->>'entryId', '')), '') is null then
        elem := elem || jsonb_build_object(
          'entryId',
          'bf-' || r.profile_id::text || '-' || (ord - 1)::text
        );
        changed := true;
      end if;
      next := next || jsonb_build_array(elem);
    end loop;
    if changed then
      update public.clients set plans = next where profile_id = r.profile_id;
      n := n + 1;
    end if;
  end loop;
  return n;
end;
$$;

revoke all on function public.backfill_plan_entry_ids() from public, anon, authenticated;
grant execute on function public.backfill_plan_entry_ids() to service_role;

select public.backfill_plan_entry_ids();

-- Point stored assignment keys at the entryId now written on the purchase.
update public.package_booking_entries a
   set entry_id = e->>'entryId',
       entry_key = e->>'entryId'
  from public.clients c
  cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
 where a.client_id = c.profile_id
   and a.plan_id = e->>'planId'
   and (
     a.entry_key = public.package_entry_match_key(e, (ord - 1)::int)
     or a.entry_key = ('legacy:' || coalesce(e->>'planId', '') || ':' || left(coalesce(e->>'startDate', ''), 10) || ':' || (ord - 1)::text)
     or (a.entry_id is not null and a.entry_id = e->>'entryId')
   );

update public.client_notices n
   set entry_key = e->>'entryId'
  from public.clients c
  cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
 where n.client_id = c.profile_id
   and n.plan_id = e->>'planId'
   and (
     n.entry_key = ''
     or n.entry_key = ('legacy:' || coalesce(e->>'planId', '') || ':' || left(coalesce(e->>'startDate', ''), 10) || ':' || (ord - 1)::text)
   )
   and (
     n.enrollment_start is null
     or left(coalesce(e->>'startDate', ''), 10) = n.enrollment_start::text
   )
   and (
     select count(*)
     from jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) x
     where x->>'planId' = n.plan_id
       and (
         n.enrollment_start is null
         or left(coalesce(x->>'startDate', ''), 10) = n.enrollment_start::text
       )
   ) = 1;

-- Accept entryId, the board legacy key, and the cancel key installed apps
-- still send. Return null when the key matches nothing or more than one row.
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
       or (
         p_key = 'legacy:' || coalesce(elem->>'planId', '') || ':' || start_text || ':' || payment || ':' || i::text
       )
       or (
         p_key = 'legacy:' || coalesce(elem->>'planId', '') || ':' || left(start_text, 10) || ':' || payment || ':' || i::text
       ) then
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

revoke all on function public.resolve_purchase_index(jsonb, text) from public, anon, authenticated;
grant execute on function public.resolve_purchase_index(jsonb, text) to service_role;

create or replace function public.resolve_purchase_key(p_plans jsonb, p_key text)
returns text
language sql
immutable
set search_path to 'public'
as $$
  select case
    when public.resolve_purchase_index(p_plans, p_key) is null then null
    else public.package_entry_match_key(
      p_plans -> public.resolve_purchase_index(p_plans, p_key),
      public.resolve_purchase_index(p_plans, p_key)
    )
  end;
$$;

revoke all on function public.resolve_purchase_key(jsonb, text) from public, anon, authenticated;
grant execute on function public.resolve_purchase_key(jsonb, text) to service_role;

create or replace function public.purchase_subscription_id(p_client uuid, p_key text)
returns text
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  plans jsonb;
  slot_plan text;
  slot_sub text;
  idx integer;
  entry jsonb;
  entry_sub text;
begin
  select c.plans, c.membership_plan_id, c.stripe_subscription_id
    into plans, slot_plan, slot_sub
  from public.clients c
  where c.profile_id = p_client;
  idx := public.resolve_purchase_index(plans, p_key);
  if idx is null then
    return null;
  end if;
  entry := plans -> idx;
  entry_sub := nullif(btrim(coalesce(entry->>'subscriptionId', '')), '');
  if entry_sub is not null then
    return entry_sub;
  end if;
  -- A leftover slot subscription is used only for the one active membership
  -- that occupies the slot. A package never inherits that subscription.
  if slot_sub is not null
     and entry->>'planId' is not distinct from slot_plan
     and coalesce(entry->>'status', '') = 'active'
     and exists (
       select 1 from public.membership_plans mp
       where mp.id = slot_plan and coalesce(mp.data->>'kind', '') = 'membership'
     )
     and (
       select count(*)
       from jsonb_array_elements(plans) other
       where other->>'planId' = slot_plan
         and coalesce(other->>'status', '') = 'active'
     ) = 1
     and not exists (
       select 1
       from jsonb_array_elements(plans) other
       where other->>'subscriptionId' = slot_sub
     ) then
    return slot_sub;
  end if;
  return null;
end;
$$;

revoke all on function public.purchase_subscription_id(uuid, text) from public, anon, authenticated;
grant execute on function public.purchase_subscription_id(uuid, text) to service_role;

-- Lock the client, re-read plans, and replace one entry. Other entries stay.
create or replace function public.patch_plan_entry(
  p_client uuid,
  p_key text,
  p_patch jsonb,
  p_remove text[] default '{}'::text[]
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  plans jsonb;
  idx integer;
  entry jsonb;
  next jsonb := '[]'::jsonb;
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
  select c.plans into plans from public.clients c where c.profile_id = p_client for update;
  if plans is null then
    raise exception 'Client not found.';
  end if;
  idx := public.resolve_purchase_index(plans, p_key);
  if idx is null then
    raise exception 'That purchase was not found.';
  end if;
  n := jsonb_array_length(plans);
  for i in 0 .. n - 1 loop
    entry := plans -> i;
    if i = idx then
      if p_patch is not null then
        entry := entry || p_patch;
      end if;
      if p_remove is not null then
        foreach drop_key in array p_remove loop
          entry := entry - drop_key;
        end loop;
      end if;
    end if;
    next := next || jsonb_build_array(entry);
  end loop;
  update public.clients set plans = next where profile_id = p_client;
  return (next -> idx);
end;
$$;

revoke all on function public.patch_plan_entry(uuid, text, jsonb, text[]) from public, anon, authenticated;
grant execute on function public.patch_plan_entry(uuid, text, jsonb, text[]) to service_role;

create or replace function public.append_plan_entry(p_client uuid, p_entry jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  plans jsonb;
  entry jsonb := coalesce(p_entry, '{}'::jsonb);
begin
  if auth.role() is distinct from 'service_role'
     and session_user not in ('postgres', 'supabase_admin') then
    raise exception 'Not allowed.';
  end if;
  if nullif(btrim(coalesce(entry->>'entryId', '')), '') is null then
    entry := entry || jsonb_build_object('entryId', gen_random_uuid()::text);
  end if;
  select c.plans into plans from public.clients c where c.profile_id = p_client for update;
  if plans is null or jsonb_typeof(plans) <> 'array' then
    plans := '[]'::jsonb;
  end if;
  if public.resolve_purchase_index(plans, entry->>'entryId') is not null then
    raise exception 'That purchase is already on the account.';
  end if;
  plans := plans || jsonb_build_array(entry);
  update public.clients set plans = plans where profile_id = p_client;
  return entry;
end;
$$;

revoke all on function public.append_plan_entry(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.append_plan_entry(uuid, jsonb) to service_role;

-- Compare-and-swap for a caller that must rewrite several fields together.
-- The write is refused when plans changed after the caller read them.
create or replace function public.replace_client_plans_locked(
  p_client uuid,
  p_expected jsonb,
  p_next jsonb,
  p_slot jsonb default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  plans jsonb;
begin
  if auth.role() is distinct from 'service_role'
     and session_user not in ('postgres', 'supabase_admin') then
    raise exception 'Not allowed.';
  end if;
  select c.plans into plans from public.clients c where c.profile_id = p_client for update;
  if plans is distinct from p_expected then
    raise exception 'Plans changed. Read them again.';
  end if;
  update public.clients
     set plans = p_next,
         membership_plan_id = case when p_slot ? 'membership_plan_id' then p_slot->>'membership_plan_id' else membership_plan_id end,
         stripe_subscription_id = case when p_slot ? 'stripe_subscription_id' then nullif(p_slot->>'stripe_subscription_id', '') else stripe_subscription_id end,
         membership_cancels_at = case when p_slot ? 'membership_cancels_at' then nullif(p_slot->>'membership_cancels_at', '')::date else membership_cancels_at end,
         pending_plan_id = case when p_slot ? 'pending_plan_id' then nullif(p_slot->>'pending_plan_id', '') else pending_plan_id end,
         pending_plan_effective_at = case when p_slot ? 'pending_plan_effective_at' then nullif(p_slot->>'pending_plan_effective_at', '')::date else pending_plan_effective_at end,
         stripe_schedule_id = case when p_slot ? 'stripe_schedule_id' then nullif(p_slot->>'stripe_schedule_id', '') else stripe_schedule_id end
   where profile_id = p_client;
  return p_next;
end;
$$;

revoke all on function public.replace_client_plans_locked(uuid, jsonb, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.replace_client_plans_locked(uuid, jsonb, jsonb, jsonb) to service_role;

create or replace function public.end_package_purchase(p_client uuid, p_key text)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  plans jsonb;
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
  select c.plans into plans from public.clients c where c.profile_id = p_client for update;
  idx := public.resolve_purchase_index(plans, p_key);
  if idx is null then
    return false;
  end if;
  held := plans -> idx;
  select coalesce(p.data->>'kind', '') into kind
  from public.membership_plans p where p.id = held->>'planId';
  if kind is distinct from 'package' then
    return false;
  end if;
  if coalesce(held->>'status', '') is distinct from 'active' then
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
    and a.entry_key = public.package_entry_match_key(held, idx)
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

-- Keep current balances. A booking dated before the purchase start stays
-- on that purchase and is recorded as preserved historical attribution.
update public.package_booking_entries a
   set attribution = 'preserved_historical'
  from public.bookings b
 where a.booking_id = b.id
   and a.entry_start is not null
   and b.date is not null
   and b.date < a.entry_start
   and a.attribution is distinct from 'preserved_historical';

create or replace function public.package_booking_reconciliation(p_client uuid default null)
returns table (
  client_id uuid,
  plan_id text,
  entry_key text,
  booking_id uuid,
  booking_date date,
  entry_start date,
  attribution text,
  attendance_status text,
  cancelled boolean,
  plan_level_used integer,
  purchase_used integer
)
language sql
stable
security definer
set search_path to 'public'
as $$
  select
    a.client_id,
    a.plan_id,
    a.entry_key,
    a.booking_id,
    b.date,
    a.entry_start,
    a.attribution,
    b.attendance_status,
    b.cancelled_at is not null,
    (
      select count(*)::int
      from public.bookings x
      where x.client_id = a.client_id
        and x.plan_id = a.plan_id
        and x.cancelled_at is null
        and coalesce(x.is_physical_assessment, false) = false
        and x.attendance_status in ('checked-in', 'no-show')
    ),
    (
      select count(*)::int
      from public.package_booking_entries y
      join public.bookings z on z.id = y.booking_id
      where y.client_id = a.client_id
        and y.entry_key = a.entry_key
        and z.cancelled_at is null
        and coalesce(z.is_physical_assessment, false) = false
        and z.attendance_status in ('checked-in', 'no-show')
    )
  from public.package_booking_entries a
  join public.bookings b on b.id = a.booking_id
  where p_client is null or a.client_id = p_client
  order by a.client_id, a.plan_id, b.date, a.booking_id;
$$;

revoke all on function public.package_booking_reconciliation(uuid) from public, anon, authenticated;
grant execute on function public.package_booking_reconciliation(uuid) to service_role;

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
  legacy integer;
  legacy_month text;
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
  today date := timezone('America/Los_Angeles', now())::date;
  start_on date;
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

  select c.plans, c.membership_plan_id, c.session_count_override, c.session_count_override_month
    into plans, slot, legacy, legacy_month
  from public.clients c
  where c.profile_id = b.client_id
  for update;
  if plans is null or jsonb_typeof(plans) <> 'array' then
    return null;
  end if;

  n := jsonb_array_length(plans);

  for i in 0 .. n - 1 loop
    elem := plans -> i;
    if elem->>'planId' is distinct from b.plan_id then
      continue;
    end if;
    if coalesce(elem->>'status', '') <> 'active' then
      continue;
    end if;
    if coalesce(elem->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then
      start_on := left(elem->>'startDate', 10)::date;
      if start_on > coalesce(b.date, today) then
        continue;
      end if;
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
        if coalesce(elem->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}'
           and left(elem->>'startDate', 10)::date > coalesce(b.date, today) then
          continue;
        end if;
        primary_key := public.package_entry_match_key(elem, i);
        exit;
      end if;
    end loop;
  end if;

  if primary_key is not null then
    for i in 0 .. n - 1 loop
      elem := plans -> i;
      if public.package_entry_match_key(elem, i) is distinct from primary_key then
        continue;
      end if;
      allowance := public.enrollment_session_allowance(
        plan, elem, to_char(today, 'YYYY-MM'),
        legacy, legacy_month, slot is not distinct from b.plan_id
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
      if coalesce(elem->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}'
         and left(elem->>'startDate', 10)::date > coalesce(b.date, today) then
        continue;
      end if;
      key := public.package_entry_match_key(elem, i);
      allowance := public.enrollment_session_allowance(
        plan, elem, to_char(today, 'YYYY-MM'),
        legacy, legacy_month, slot is not distinct from b.plan_id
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

  insert into public.package_booking_entries (booking_id, client_id, plan_id, entry_key, entry_id, entry_start, attribution)
  select p_booking, b.client_id, b.plan_id, chosen, nullif(plan_elem->>'entryId', ''),
         case when coalesce(plan_elem->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}' then left(plan_elem->>'startDate', 10)::date end,
         case
           when b.date is not null
            and coalesce(plan_elem->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}'
            and b.date < left(plan_elem->>'startDate', 10)::date
           then 'preserved_historical'
           else 'counted'
         end
  from jsonb_array_elements(plans) with ordinality as t(plan_elem, ord)
  where public.package_entry_match_key(plan_elem, (ord - 1)::int) = chosen
  limit 1
  on conflict (booking_id) do nothing;

  return chosen;
end;
$$;

revoke all on function public.assign_package_booking(uuid) from public, anon, authenticated;
grant execute on function public.assign_package_booking(uuid) to service_role;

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
    join public.clients cl on cl.profile_id = p_client
    where c.entry_key is distinct from p_entry_key
      and coalesce(c.entry->>'status', '') = 'active'
      and (c.entry->>'endsAt' is null or left(c.entry->>'endsAt', 10) >= to_char(timezone('America/Los_Angeles', now()), 'YYYY-MM-DD'))
      and (c.sessions_left is null or c.sessions_left > 0)
      and not public.session_entry_bank_processing(p_client, c.entry)
      and (
        to_regprocedure('public.primary_access_frozen(jsonb,date)') is null
        or not public.primary_access_frozen(c.entry, timezone('America/Los_Angeles', now())::date)
      )
      and coalesce(cl.membership_paused, false) = false
  );
$$;

revoke all on function public.client_has_other_sessions(uuid, text) from public, anon, authenticated;
grant execute on function public.client_has_other_sessions(uuid, text) to service_role;

-- Ambiguous legacy dismiss is rejected. A key must name one notice.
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
  plans jsonb;
  resolved text;
  matches integer;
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

  select c.plans into plans from public.clients c where c.profile_id = me;
  if nullif(p_entry_key, '') is not null then
    resolved := public.resolve_purchase_key(plans, p_entry_key);
    if resolved is null then
      raise exception 'That purchase was not found.';
    end if;
  else
    select count(*) into matches
    from jsonb_array_elements(coalesce(plans, '[]'::jsonb)) e
    where e->>'planId' = p_plan
      and left(coalesce(e->>'startDate', ''), 10) = p_start::text;
    if matches <> 1 then
      raise exception 'Update the app to close this reminder.';
    end if;
    select public.package_entry_match_key(e, (ord - 1)::int) into resolved
    from jsonb_array_elements(coalesce(plans, '[]'::jsonb)) with ordinality as t(e, ord)
    where e->>'planId' = p_plan
      and left(coalesce(e->>'startDate', ''), 10) = p_start::text;
  end if;

  update public.client_notices
     set dismissed_at = now(),
         forfeited = client_notices.forfeited or lose
   where client_id = me
     and plan_id = p_plan
     and enrollment_start = p_start
     and kind = p_kind
     and entry_key = resolved;

  if not found then
    insert into public.client_notices (
      client_id, kind, plan_id, enrollment_start, entry_key, title, body, forfeited, dismissed_at
    ) values (
      me, p_kind, p_plan, p_start, resolved,
      case when lose then 'Renew now at ' || pct::text || '% off' else 'Renew now' end,
      case when lose
        then 'The ' || pct::text || '% renewal discount on this package has been given up.'
        else 'Renewal reminder closed.'
      end,
      lose, now()
    );
  end if;
end;
$$;

revoke all on function public.dismiss_package_renewal(text, date, text, text) from public, anon;
grant execute on function public.dismiss_package_renewal(text, date, text, text) to authenticated, service_role;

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
  plans jsonb;
  resolved text;
  matches integer;
begin
  if me is null then
    raise exception 'Not signed in.';
  end if;
  if p_kind not in ('package_used_up', 'membership_used_up', 'sessions_low') then
    raise exception 'Unknown reminder.';
  end if;
  select c.plans into plans from public.clients c where c.profile_id = me;
  if nullif(p_entry_key, '') is not null then
    resolved := public.resolve_purchase_key(plans, p_entry_key);
    if resolved is null then
      raise exception 'That purchase was not found.';
    end if;
  else
    select count(*) into matches
    from public.client_notices n
    where n.client_id = me
      and n.plan_id = p_plan
      and n.enrollment_start = p_start
      and n.kind = p_kind
      and n.dismissed_at is null;
    if matches <> 1 then
      raise exception 'Update the app to close this reminder.';
    end if;
    select n.entry_key into resolved
    from public.client_notices n
    where n.client_id = me
      and n.plan_id = p_plan
      and n.enrollment_start = p_start
      and n.kind = p_kind
      and n.dismissed_at is null;
  end if;

  update public.client_notices
     set dismissed_at = now()
   where client_id = me
     and plan_id = p_plan
     and enrollment_start = p_start
     and kind = p_kind
     and entry_key = resolved
     and dismissed_at is null;
end;
$$;

revoke all on function public.dismiss_session_notice(text, date, text, text) from public, anon, authenticated;
grant execute on function public.dismiss_session_notice(text, date, text, text) to authenticated;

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
  resolved text;
  used_n integer := 0;
begin
  if auth.uid() is null
     or not (
       public.is_owner()
       or public.has_coach_permission(auth.uid(), 'edit_plans')
     ) then
    raise exception 'Not allowed.';
  end if;
  if p_remaining is not null and p_remaining < 0 then
    raise exception 'Remaining sessions cannot be negative.';
  end if;
  perform public.repair_package_booking_entries();
  select c.plans into plans from public.clients c where c.profile_id = p_client for update;
  if plans is null then
    raise exception 'Client not found.';
  end if;
  resolved := public.resolve_purchase_key(plans, p_entry_key);
  if resolved is null then
    raise exception 'Purchase not found.';
  end if;
  if not exists (
    select 1
    from jsonb_array_elements(plans) e
    join public.membership_plans mp on mp.id = e->>'planId'
    where (e->>'entryId' = resolved or public.package_entry_match_key(e, 0) = resolved)
      and coalesce(mp.data->>'kind', '') = 'package'
  ) then
    raise exception 'Remaining sessions on a membership are saved with the plan.';
  end if;
  execute 'select used from public.session_entry_counts($1) where entry_key = $2'
    into used_n using p_client, resolved;
  if used_n is null then
    raise exception 'No session count for that purchase.';
  end if;
  insert into public.session_remaining_rpc_guard (txid, client_id)
  values (txid_current(), p_client)
  on conflict do nothing;
  if p_remaining is null then
    perform public.patch_plan_entry(p_client, resolved, null, array['maxSessionsOverride', 'maxSessionsOverrideMonth']);
  else
    perform public.patch_plan_entry(
      p_client,
      resolved,
      jsonb_build_object('maxSessionsOverride', p_remaining + used_n),
      '{}'::text[]
    );
  end if;
  delete from public.session_remaining_rpc_guard
   where txid = txid_current() and client_id = p_client;
end;
$$;

revoke all on function public.set_entry_sessions_remaining(uuid, text, integer) from public, anon, authenticated;
grant execute on function public.set_entry_sessions_remaining(uuid, text, integer) to authenticated, service_role;

-- Do not auto-switch a client whose slot still bills a live subscription.
-- The display primary and membership_plan_id stay with that billed purchase.
-- Rename the installed switch body first so the wrapper can call it.
do $$
begin
  if to_regprocedure('public.sync_primary_membership_unlocked(uuid)') is null
     and to_regprocedure('public.sync_primary_membership(uuid)') is not null then
    alter function public.sync_primary_membership(uuid) rename to sync_primary_membership_unlocked;
  end if;
end $$;

create or replace function public.client_has_live_subscription(p_client uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1 from public.clients c
    where c.profile_id = p_client
      and nullif(btrim(coalesce(c.stripe_subscription_id, '')), '') is not null
  ) or exists (
    select 1
    from public.clients c
    cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
    where c.profile_id = p_client
      and coalesce(e->>'status', '') = 'active'
      and nullif(btrim(coalesce(e->>'subscriptionId', '')), '') is not null
  );
$$;

revoke all on function public.client_has_live_subscription(uuid) from public, anon, authenticated;
grant execute on function public.client_has_live_subscription(uuid) to service_role;

create or replace function public.sync_primary_membership(p_client uuid)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if p_client is null then
    return false;
  end if;
  if to_regprocedure('public.primary_switch_is_on()') is not null
     and not public.primary_switch_is_on() then
    return false;
  end if;
  if public.client_has_live_subscription(p_client) then
    return false;
  end if;
  if to_regprocedure('public.sync_primary_membership_unlocked(uuid)') is null then
    return false;
  end if;
  return public.sync_primary_membership_unlocked(p_client);
end;
$$;

revoke all on function public.sync_primary_membership(uuid) from public, anon, authenticated;
grant execute on function public.sync_primary_membership(uuid) to service_role;
revoke all on function public.sync_primary_membership_unlocked(uuid) from public, anon, authenticated;
grant execute on function public.sync_primary_membership_unlocked(uuid) to service_role;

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
    select *
    from public.package_end_schedules
    where ended_at is null and cancelled_at is null and ends_at <= now()
    for update
  loop
    begin
      if public.end_package_purchase(s.client_id, s.entry_key) then
        perform public.promote_after_package_end(s.client_id);
        update public.package_end_schedules
           set ended_at = now()
         where client_id = s.client_id and entry_key = s.entry_key
           and ended_at is null;
        update public.client_notices
           set dismissed_at = now()
         where client_id = s.client_id
           and entry_key = s.entry_key
           and kind = 'package_used_up'
           and dismissed_at is null;
        n := n + 1;
      else
        -- Recheck failed. Leave the schedule open only while the purchase
        -- is still used up and waiting. A restored balance cancels it.
        if exists (
          select 1 from public.session_entry_counts(s.client_id) c
          where c.entry_key = s.entry_key
            and c.sessions_left is not null
            and c.sessions_left > 0
        ) then
          update public.package_end_schedules
             set cancelled_at = now()
           where client_id = s.client_id and entry_key = s.entry_key
             and ended_at is null and cancelled_at is null;
        end if;
      end if;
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
  client_id uuid;
  n integer := 0;
begin
  if public.session_low_alerts_are_on() then
    for client_id in
      select c.profile_id from public.clients c
    loop
      perform public.refresh_client_session_state(client_id);
      n := n + 1;
    end loop;
    update public.session_feature_flags
       set alerts_first_run_done = true
     where id and alerts_first_run_done = false;
  end if;
  if public.package_end_removal_is_on() then
    perform public.apply_due_package_ends();
  end if;
  return n;
end;
$$;

revoke all on function public.scan_session_alerts() from public, anon, authenticated;
grant execute on function public.scan_session_alerts() to service_role;

-- Refresh must not delete an outbox row that delivery has already claimed.
create or replace function public.session_alert_outbox_claimed(
  p_client uuid, p_entry text, p_cycle text, p_threshold text
) returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1 from public.session_alert_deliveries d
    where d.client_id = p_client
      and d.entry_key = p_entry
      and d.cycle_key = p_cycle
      and d.threshold = p_threshold
      and d.status in ('claimed', 'sent')
  );
$$;

revoke all on function public.session_alert_outbox_claimed(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.session_alert_outbox_claimed(uuid, text, text, text) to service_role;

-- Schedule the alert worker only when this database has its own functions URL.
-- A staging copy with no URL does not call the production project.
do $$
declare
  existing bigint;
  base text;
begin
  select nullif(btrim(functions_base_url), '') into base
  from public.session_feature_flags where id;
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    select jobid into existing from cron.job where jobname = 'session-low-alerts';
    if existing is not null then
      perform cron.unschedule(existing);
    end if;
  end if;
  if base is null then
    raise notice 'session-low-alerts was not scheduled because session_feature_flags.functions_base_url is empty.';
    return;
  end if;
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.schedule(
      'session-low-alerts',
      '7 * * * *',
      format(
        $cron$
        select net.http_post(
          url := %L,
          headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'x-cron-secret', (select public.cron_vault_secret())
          ),
          body := '{}'::jsonb,
          timeout_milliseconds := 120000
        );
        $cron$,
        base || '/functions/v1/session-low-alerts'
      )
    );
  end if;
end $$;

notify pgrst, 'reload schema';
