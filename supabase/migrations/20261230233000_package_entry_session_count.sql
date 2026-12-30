-- Count each package purchase on its own sessions.
--
-- Do not apply this to the live database until the owner says so.
-- Starts from the live definitions of sessions_consumed and
-- sessions_toward_booking_limit. Membership month and freeze windows stay
-- as they are. client_plan_allowance is not replaced: it returns the
-- allowance, and the lifetime booking count lives in the two functions below.
--
-- Existing package entries are stamped legacyPlanCount so today's remaining
-- numbers stay the same. A package bought after this runs gets startedAt
-- and counts only bookings from that timestamp, including a second purchase
-- on the same day. Bookings already used on an ended or cancelled entry stay
-- on that entry.
--
-- Nothing here rewrites maxSessionsOverride. Nothing calls Stripe.

-- Stamp current package rows before the new count is used.
update public.clients c
   set plans = (
     select coalesce(jsonb_agg(
       case
         when coalesce(mp.data->>'kind', '') = 'package'
          and not (e ? 'legacyPlanCount')
         then e || jsonb_build_object('legacyPlanCount', true)
         else e
       end
       order by ord
     ), '[]'::jsonb)
     from jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) with ordinality as t(e, ord)
     left join public.membership_plans mp on mp.id = e->>'planId'
   )
 where exists (
   select 1
   from jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
   join public.membership_plans mp on mp.id = e->>'planId'
   where coalesce(mp.data->>'kind', '') = 'package'
     and not (e ? 'legacyPlanCount')
 );

create or replace function public.package_entry_start_at(p_entry jsonb)
returns timestamptz
language sql
immutable
set search_path to 'public'
as $$
  select case
    when nullif(p_entry->>'startedAt', '') is not null then (p_entry->>'startedAt')::timestamptz
    when coalesce(p_entry->>'startDate', '') ~ '^\d{4}-\d{2}-\d{2}'
      then (left(p_entry->>'startDate', 10)::timestamp at time zone 'America/Los_Angeles')
    else null
  end;
$$;

revoke all on function public.package_entry_start_at(jsonb) from public, anon, authenticated;
grant execute on function public.package_entry_start_at(jsonb) to service_role;

-- Which package entry a booking belongs to. Ended and cancelled entries
-- keep the bookings that happened while they were the current purchase.
create or replace function public.package_booking_entry_key(
  p_client uuid,
  p_booking uuid
) returns text
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  plans jsonb;
  booking record;
  elem jsonb;
  i integer;
  n integer;
  best_key text;
  best_at timestamptz;
  start_at timestamptz;
  key text;
  legacy_only boolean := true;
  saw_active boolean := false;
begin
  select c.plans into plans from public.clients c where c.profile_id = p_client;
  select b.id, b.plan_id, b.created_at, b.date, b.slot_min
    into booking
  from public.bookings b
  where b.id = p_booking and b.client_id = p_client;
  if booking.id is null or booking.plan_id is null then
    return null;
  end if;

  n := jsonb_array_length(coalesce(plans, '[]'::jsonb));
  for i in 0 .. n - 1 loop
    elem := plans -> i;
    if elem->>'planId' is distinct from booking.plan_id then
      continue;
    end if;
    if coalesce(elem->>'status', '') = 'active' then
      saw_active := true;
      if coalesce((elem->>'legacyPlanCount')::boolean, false) is not true then
        legacy_only := false;
      end if;
    end if;
    if jsonb_typeof(elem->'bookedIds') = 'array' and elem->'bookedIds' ? booking.id::text then
      return public.session_entry_key(elem, i);
    end if;
  end loop;

  -- Current purchases that were stamped at go-live keep the old plan-wide count.
  if saw_active and legacy_only then
    return 'legacy-plan';
  end if;

  for i in 0 .. n - 1 loop
    elem := plans -> i;
    if elem->>'planId' is distinct from booking.plan_id then
      continue;
    end if;
    start_at := public.package_entry_start_at(elem);
    if start_at is null or booking.created_at < start_at then
      continue;
    end if;
    key := public.session_entry_key(elem, i);
    if best_at is null or start_at > best_at or (start_at = best_at and i > 0) then
      best_at := start_at;
      best_key := key;
    end if;
  end loop;
  return best_key;
end;
$$;

revoke all on function public.package_booking_entry_key(uuid, uuid) from public, anon, authenticated;
grant execute on function public.package_booking_entry_key(uuid, uuid) to service_role;

create or replace function public.package_booking_counts_now(p_client uuid, p_plan text, p_booking uuid)
returns boolean
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  key text;
  elem jsonb;
  i integer;
  n integer;
  plans jsonb;
begin
  key := public.package_booking_entry_key(p_client, p_booking);
  if key is null then
    return false;
  end if;
  if key = 'legacy-plan' then
    return true;
  end if;
  select c.plans into plans from public.clients c where c.profile_id = p_client;
  n := jsonb_array_length(coalesce(plans, '[]'::jsonb));
  for i in 0 .. n - 1 loop
    elem := plans -> i;
    if public.session_entry_key(elem, i) = key
       and coalesce(elem->>'status', '') = 'active'
       and elem->>'planId' = p_plan then
      return true;
    end if;
  end loop;
  return false;
end;
$$;

revoke all on function public.package_booking_counts_now(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.package_booking_counts_now(uuid, text, uuid) to service_role;

-- Live body, with package counts limited to the current purchase once a
-- post-go-live entry exists. Membership windows are unchanged.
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

-- A new package purchase, or a replaced start on the same plan, starts its
-- own count and closes the previous purchase's open renewal notices.
create or replace function public.stamp_package_purchase_count()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  next jsonb := '[]'::jsonb;
  incoming jsonb;
  prior jsonb;
  kind text;
  is_new boolean;
begin
  if new.plans is null or jsonb_typeof(new.plans) <> 'array' then
    return new;
  end if;
  for incoming in select value from jsonb_array_elements(new.plans)
  loop
    select data->>'kind' into kind from public.membership_plans where id = incoming->>'planId';
    if kind = 'package' and coalesce(incoming->>'status', '') = 'active' then
      prior := null;
      if tg_op = 'UPDATE' and old.plans is not null and jsonb_typeof(old.plans) = 'array' then
        select e into prior
        from jsonb_array_elements(old.plans) e
        where e->>'planId' is not distinct from incoming->>'planId'
          and (
            (nullif(incoming->>'entryId', '') is not null and e->>'entryId' = incoming->>'entryId')
            or (
              nullif(incoming->>'entryId', '') is null
              and coalesce(e->>'startDate', '') = coalesce(incoming->>'startDate', '')
              and coalesce(e->>'status', '') = 'active'
            )
          )
        limit 1;
      end if;
      is_new := prior is null
        or coalesce(prior->>'startDate', '') is distinct from coalesce(incoming->>'startDate', '');
      if is_new then
        incoming := (incoming - 'legacyPlanCount')
          || jsonb_build_object('startedAt', coalesce(nullif(incoming->>'startedAt', ''), to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')));
        update public.client_notices
           set dismissed_at = now()
         where client_id = new.profile_id
           and plan_id = incoming->>'planId'
           and client_notices.kind in ('package_full', 'package_discount', 'package_used_up')
           and dismissed_at is null
           and (
             enrollment_start is null
             or enrollment_start < left(coalesce(incoming->>'startDate', ''), 10)::date
             or enrollment_start is distinct from left(coalesce(incoming->>'startDate', ''), 10)::date
           );
      elsif prior ? 'legacyPlanCount' and not (incoming ? 'legacyPlanCount') then
        incoming := incoming || jsonb_build_object('legacyPlanCount', true);
      end if;
      if prior ? 'startedAt' and not (incoming ? 'startedAt') then
        incoming := incoming || jsonb_build_object('startedAt', prior->>'startedAt');
      end if;
    end if;
    next := next || jsonb_build_array(incoming);
  end loop;
  new.plans := next;
  return new;
end;
$$;

revoke all on function public.stamp_package_purchase_count() from public, anon, authenticated;

drop trigger if exists stamp_package_purchase_count on public.clients;
create trigger stamp_package_purchase_count
  before insert or update of plans on public.clients
  for each row
  execute function public.stamp_package_purchase_count();

notify pgrst, 'reload schema';
