-- Count only bookings linked to the package when a calendar expiry runs.
--
-- Do not apply this to the live database until the owner says so.
-- Do not edit 20261228233000_package_calendar_expiry.sql; that file may
-- already be applied. This migration replaces the two functions it added.
--
-- Owner rule (Dec 29, 2026): a session counts against a package only when
-- the booking was made on that package. An unlinked booking, no-show, or
-- check-in — including one from before the package started — does not
-- count against any package. public.sessions_consumed already uses that
-- rule. package_expiry_sessions_left now calls it, so the expiry job and
-- Access Hub agree.
--
-- Before the job sets maxSessionsOverride to 0, it saves the allowance
-- that was in force as maxSessionsOverrideBeforeExpiry.
--
-- Early and late cancels still give the session back. A no-show or
-- check-in booked on that package still consumes. Custom per-enrollment
-- counts (maxSessionsOverride) stay the allowance.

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
  override integer;
begin
  select data into plan from public.membership_plans where id = p_plan;
  override := nullif(p_elem->>'maxSessionsOverride', '')::integer;
  allowance := coalesce(override, nullif(plan->>'maxSessions', '')::integer, 0);
  allowance := allowance + coalesce(nullif(p_elem->>'rolloverSessions', '')::integer, 0);
  consumed := public.sessions_consumed(p_client, p_plan);
  return greatest(allowance - coalesce(consumed, 0), 0);
end;
$$;

revoke all on function public.package_expiry_sessions_left(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function public.package_expiry_sessions_left(uuid, text, jsonb) to service_role;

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
      update public.clients set plans = next_plans where profile_id = client_row.profile_id;
    end if;
  end loop;
  return changed;
end;
$$;

revoke all on function public.expire_due_packages() from public, anon, authenticated;
grant execute on function public.expire_due_packages() to service_role;

-- Older app builds rewrite clients.plans without the expiry keys.
-- Keep them unless the incoming JSON writes a new value.
create or replace function public.preserve_package_expiry_keys_on_plans_update()
returns trigger
language plpgsql
set search_path to 'public'
as $$
declare
  next jsonb := '[]'::jsonb;
  incoming jsonb;
  merged jsonb;
  match jsonb;
begin
  if new.plans is null or jsonb_typeof(new.plans) <> 'array' then
    return new;
  end if;
  if old.plans is null or jsonb_typeof(old.plans) <> 'array' then
    return new;
  end if;

  for incoming in select value from jsonb_array_elements(new.plans)
  loop
    merged := incoming;
    match := null;
    select e into match
    from jsonb_array_elements(old.plans) e
    where e->>'planId' is not distinct from incoming->>'planId'
      and coalesce(e->>'subscriptionId', '') = coalesce(incoming->>'subscriptionId', '')
      and coalesce(e->>'entryId', '') = coalesce(incoming->>'entryId', '')
      and coalesce(e->>'startDate', '') = coalesce(incoming->>'startDate', '')
    limit 1;
    if match is not null then
      if not (incoming ? 'sessionsRemainingAtExpiry')
         and nullif(match->>'sessionsRemainingAtExpiry', '') is not null then
        merged := merged || jsonb_build_object(
          'sessionsRemainingAtExpiry', (match->>'sessionsRemainingAtExpiry')::integer
        );
      end if;
      if not (incoming ? 'maxSessionsOverrideBeforeExpiry')
         and nullif(match->>'maxSessionsOverrideBeforeExpiry', '') is not null then
        merged := merged || jsonb_build_object(
          'maxSessionsOverrideBeforeExpiry', (match->>'maxSessionsOverrideBeforeExpiry')::integer
        );
      end if;
      if not (incoming ? 'expiredAt')
         and nullif(match->>'expiredAt', '') is not null then
        merged := merged || jsonb_build_object('expiredAt', match->>'expiredAt');
      end if;
    end if;
    next := next || jsonb_build_array(merged);
  end loop;

  new.plans := next;
  return new;
end;
$$;

drop trigger if exists preserve_package_expiry_keys_on_plans_update on public.clients;
create trigger preserve_package_expiry_keys_on_plans_update
  before update of plans on public.clients
  for each row
  execute function public.preserve_package_expiry_keys_on_plans_update();

notify pgrst, 'reload schema';
