-- Calendar expiry for packages.
--
-- Do not apply this to the live database until the owner says so.
-- Deploy package-expiry-alerts before the hourly timer can send mail.
--
-- When a package enrollment's endsAt is before today in America/Los_Angeles,
-- the enrollment is marked expired, the unused session count is saved on
-- the row, and the remaining allowance is set to 0. Memberships are never
-- touched, including a paused Stripe membership and a membership that
-- renews on the 21st. A package with no endsAt is not expired, including
-- a plan whose catalog expiration switch is off.
--
-- The first run also closes packages whose end date has already passed
-- and that are still status active. That includes unused sessions.
--
-- If the earlier used-up tables exist, an open package_end_schedules row
-- for the same purchase is cancelled so the 48-hour used-up job does not
-- also close it. This file does not create those tables.
--
-- Emails are queued once per purchase. The Edge Function sends them.
-- Nothing here calls Stripe or sends mail by itself.

create table if not exists public.package_expiry_outbox (
  client_id uuid not null references public.profiles (id) on delete cascade,
  plan_id text not null,
  enrollment_start date not null,
  plan_name text not null,
  client_name text not null,
  expired_on date not null,
  sessions_remaining integer not null,
  client_email_sent_at timestamptz,
  owner_email_sent_at timestamptz,
  created_at timestamptz not null default now(),
  primary key (client_id, plan_id, enrollment_start)
);

comment on table public.package_expiry_outbox is
  'One expiry notice per package purchase. The Edge Function sends the client email and the owner email once each.';

alter table public.package_expiry_outbox enable row level security;

revoke all on table public.package_expiry_outbox from public, anon, authenticated;
grant all on table public.package_expiry_outbox to service_role;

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
  select count(*)::integer into consumed
  from public.bookings b
  where b.client_id = p_client
    and b.cancelled_at is null
    and coalesce(b.is_physical_assessment, false) = false
    and coalesce(b.attendance_status, '') in ('checked-in', 'no-show', 'attended')
    and (
      b.plan_id = p_plan
      or (
        coalesce(b.plan_id, '') = ''
        and b.session_type = any (
          select jsonb_array_elements_text(coalesce(plan->'allowedTypes', '[]'::jsonb))
        )
      )
    );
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
      plan_name := coalesce(nullif(plan->>'name', ''), 'package');
      client_name := client_row.client_name;
      elem := elem || jsonb_build_object(
        'status', 'expired',
        'expiredAt', to_char(today, 'YYYY-MM-DD'),
        'sessionsRemainingAtExpiry', left_n,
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

do $$
declare
  existing bigint;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and exists (select 1 from pg_extension where extname = 'pg_net') then
    select jobid into existing from cron.job where jobname = 'package-expiry-alerts';
    if existing is null then
      perform cron.schedule(
        'package-expiry-alerts',
        '17 * * * *',
        $cron$
        select net.http_post(
          url := 'https://rivhgutksyddeckieknc.supabase.co/functions/v1/package-expiry-alerts',
          headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'x-cron-secret', (select public.cron_vault_secret())
          ),
          body := '{}'::jsonb,
          timeout_milliseconds := 120000
        );
        $cron$
      );
    end if;
  end if;
end $$;

notify pgrst, 'reload schema';
