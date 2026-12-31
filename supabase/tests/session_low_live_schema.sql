-- Faithful local copy of the live session helpers and the triggers that
-- fire when a package ends. Never run against the live project.

create schema if not exists auth;
create or replace function auth.uid() returns uuid
language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid;
$$;
create or replace function auth.role() returns text
language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claim.role', true), ''), 'service_role');
$$;

do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
do $$ begin create role anon; exception when duplicate_object then null; end $$;
do $$ begin create role service_role; exception when duplicate_object then null; end $$;

create table public.profiles (
  id uuid primary key,
  role text,
  name text,
  email text,
  deleted_at timestamptz
);
create table public.membership_plans (id text primary key, data jsonb);
create table public.clients (
  profile_id uuid primary key references public.profiles(id),
  plans jsonb not null default '[]'::jsonb,
  membership_plan_id text,
  session_count_override integer,
  session_count_override_month text,
  membership_paused boolean not null default false,
  membership_paused_at date,
  membership_freeze_ends_at date,
  billing_anchor_day integer,
  has_outstanding_balance boolean not null default false,
  stripe_subscription_id text,
  stripe_customer_id text,
  outstanding_balance_cents integer,
  outstanding_invoice_id text,
  outstanding_invoice_url text,
  outstanding_since timestamptz,
  marketing_opt_out boolean,
  membership_cancels_at date,
  pending_plan_id text,
  pending_plan_effective_at date,
  stripe_schedule_id text
);
create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  client_id uuid,
  trainer_id uuid,
  date date,
  slot_min int,
  plan_id text,
  attendance_status text,
  cancelled_at timestamptz,
  is_physical_assessment boolean default false,
  created_at timestamptz not null default now()
);
create table public.client_notices (
  id uuid primary key default gen_random_uuid(),
  client_id uuid,
  kind text,
  plan_id text not null default '',
  enrollment_start date,
  title text,
  body text,
  forfeited boolean not null default false,
  dismissed_at timestamptz,
  created_at timestamptz not null default now(),
  constraint client_notices_kind check (kind in (
    'package_discount', 'package_full', 'package_confirmed', 'balance_due', 'session_refund'
  )),
  constraint client_notices_one unique (client_id, kind, plan_id, enrollment_start)
);
create table public.package_renewal_charges (
  idempotency_key text primary key,
  client_id uuid,
  plan_id text,
  enrollment_start date,
  status text,
  confirmed_at timestamptz
);
create table public.plan_payment_grants (
  payment_intent_id text primary key,
  profile_id uuid,
  plan_id text,
  status text not null check (status in ('processing', 'succeeded', 'revoked')),
  snapshot jsonb,
  granted_at timestamptz,
  settled_at timestamptz,
  created_at timestamptz not null default now()
);
create table public.merit_badges (
  client_id uuid,
  badge_key text,
  earned_method text,
  revoked_at timestamptz,
  revoked_by_user_id uuid
);
create unique index merit_badges_client_badge_active_uniq
  on public.merit_badges (client_id, badge_key) where revoked_at is null;
create table public.email_templates (
  key text primary key,
  name text not null,
  trigger text not null,
  enabled boolean not null default true,
  subject text not null,
  body text not null
);
create table public.gym_membership_pending (
  client_id uuid,
  kind text
);
create table public.client_event_alerts (
  kind text,
  ref text,
  recipient_id uuid,
  caller_id uuid,
  primary key (kind, ref, recipient_id)
);

create or replace function public.current_user_role() returns text
language sql stable as $$ select coalesce(current_setting('test.role', true), 'service_role') $$;

create or replace function public.is_owner() returns boolean
language sql stable as $$ select public.current_user_role() = 'owner' $$;

create or replace function public.is_coach() returns boolean
language sql stable as $$ select public.current_user_role() = 'coach' $$;
create or replace function public.has_coach_permission(p_uid uuid, p_perm text) returns boolean
language sql stable as $$ select public.current_user_role() = 'owner' or public.current_user_role() = 'coach' $$;

create or replace function public.membership_stamp_applies(p_stamp text, p_period_key text, p_today date, p_period_start date)
returns boolean language sql immutable as $$
  select case
    when p_stamp is null or p_stamp = '' then false
    when p_stamp = p_period_key then true
    when p_stamp ~ '^\d{4}-\d{2}$' and (
      p_period_key = p_stamp
      or p_period_key like p_stamp || '-%'
      or to_char(p_period_start, 'YYYY-MM') = p_stamp
    ) then true
    else false
  end;
$$;

create or replace function public.membership_override_applies(p_stamp text, p_period_key text, p_today date, p_period_start date)
returns boolean language sql immutable as $$
  select case
    when p_stamp is null or p_stamp = '' then true
    when p_stamp = p_period_key then true
    else public.membership_stamp_applies(p_stamp, p_period_key, p_today, p_period_start)
  end;
$$;

create or replace function public.membership_date_in_window(p_date date, p_start date, p_end date, p_open boolean)
returns boolean language sql immutable as $$
  select p_date is not null
     and p_start is not null
     and p_date >= p_start
     and (p_open or p_end is null or p_date < p_end);
$$;

create or replace function public.membership_billing_window(
  p_enrollment jsonb, p_anchor integer, p_today date, p_unpaid boolean default false,
  out period_start date, out period_end date, out open_ended boolean, out period_key text
) language plpgsql stable as $$
declare
  stored_start text;
  stored_end text;
begin
  stored_start := nullif(p_enrollment->>'billingPeriodStart', '');
  stored_end := nullif(p_enrollment->>'billingPeriodEnd', '');
  if stored_start ~ '^\d{4}-\d{2}-\d{2}$' and stored_end ~ '^\d{4}-\d{2}-\d{2}$' then
    period_start := stored_start::date;
    period_end := stored_end::date;
    open_ended := p_today >= period_end;
    period_key := stored_start;
    return;
  end if;
  period_start := date_trunc('month', p_today)::date;
  period_end := (period_start + interval '1 month')::date;
  open_ended := false;
  period_key := to_char(period_start, 'YYYY-MM-DD');
end;
$$;

create or replace function public.client_plan_hold(
  p_client uuid, p_plan text,
  out held integer, out held_from date, out held_until date, out frozen_from date
) language plpgsql stable as $$
declare
  enrollment jsonb;
begin
  select e into enrollment
  from public.clients c
  cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
  where c.profile_id = p_client
    and e->>'planId' = p_plan
    and coalesce(e->>'status', '') = 'active'
  limit 1;
  if enrollment is null
     or coalesce(enrollment->>'heldFrom', '') !~ '^\d{4}-\d{2}-\d{2}$'
     or coalesce(enrollment->>'heldUntil', '') !~ '^\d{4}-\d{2}-\d{2}$' then
    return;
  end if;
  held := greatest(coalesce(nullif(enrollment->>'heldSessions', '')::int, 0), 0);
  held_from := (enrollment->>'heldFrom')::date;
  held_until := (enrollment->>'heldUntil')::date;
  frozen_from := coalesce(nullif(enrollment->>'frozenFrom', '')::date, held_from);
end;
$$;

-- Live bodies from 20261223120000. The new migration must leave these alone.
create or replace function public.enrollment_session_allowance(
  p_plan jsonb, p_enrollment jsonb, p_month text, p_legacy integer, p_legacy_month text, p_legacy_applies boolean
) returns integer language plpgsql stable as $$
declare
  kind text;
  base integer;
  limited boolean;
  override integer;
  override_month text;
  rollover integer := 0;
  today date := timezone('America/Los_Angeles', now())::date;
  w_start date;
  w_end date;
  w_open boolean;
  w_key text;
begin
  if p_plan is null then return null; end if;
  kind := coalesce(p_plan->>'kind', '');
  if kind in ('program', 'nutritionProgram') then return null; end if;
  base := coalesce((p_plan->>'maxSessions')::int, 0);
  limited := base > 0;
  if kind = 'membership' then
    select b.period_start, b.period_end, b.open_ended, b.period_key
      into w_start, w_end, w_open, w_key
    from public.membership_billing_window(p_enrollment, null, today, false) b;
  else
    w_key := coalesce(nullif(p_month, ''), to_char(today, 'YYYY-MM'));
    w_start := today;
  end if;
  if kind = 'membership' and p_enrollment is not null
     and public.membership_stamp_applies(p_enrollment->>'rolloverMonth', w_key, today, w_start) then
    rollover := greatest(coalesce((p_enrollment->>'rolloverSessions')::int, 0), 0);
  end if;
  if p_enrollment is not null and nullif(p_enrollment->>'maxSessionsOverride', '') is not null then
    override := (p_enrollment->>'maxSessionsOverride')::int;
    override_month := nullif(p_enrollment->>'maxSessionsOverrideMonth', '');
    if kind <> 'membership' or public.membership_override_applies(override_month, w_key, today, w_start) then
      base := greatest(override, 0);
      limited := true;
    end if;
  elsif coalesce(p_legacy_applies, false) and p_legacy is not null then
    if kind <> 'membership' or public.membership_override_applies(p_legacy_month, w_key, today, w_start) then
      base := greatest(p_legacy, 0);
      limited := true;
    end if;
  end if;
  base := base + rollover;
  if rollover > 0 then limited := true; end if;
  if not limited then return null; end if;
  return greatest(base, 0);
end;
$$;

create or replace function public.client_plan_allowance(p_client uuid, p_plan text)
returns integer language plpgsql stable security definer set search_path to 'public' as $$
declare
  plan jsonb;
  kind text;
  n_active integer := 0;
  total integer := 0;
  saw_unlimited boolean := false;
  entry jsonb;
  entry_base integer;
  entry_limited boolean;
  enrollment jsonb;
  base integer;
  limited boolean;
begin
  if p_plan is null or p_plan like 'single:%' then return null; end if;
  select data into plan from public.membership_plans where id = p_plan;
  if plan is null then return null; end if;
  kind := coalesce(plan->>'kind', '');
  if kind in ('program', 'nutritionProgram') then return null; end if;
  select count(*) into n_active
  from public.clients c
  cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
  where c.profile_id = p_client and e->>'planId' = p_plan and coalesce(e->>'status', '') = 'active';
  if coalesce(n_active, 0) <= 1 then
    base := coalesce((plan->>'maxSessions')::int, 0);
    limited := base > 0;
    select e into enrollment
    from public.clients c
    cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
    where c.profile_id = p_client and e->>'planId' = p_plan and coalesce(e->>'status', '') = 'active'
    limit 1;
    if enrollment is null and kind = 'package' then
      if exists (
        select 1 from public.clients c
        cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
        where c.profile_id = p_client and e->>'planId' = p_plan and coalesce(e->>'status', '') = 'ended'
      ) then
        return 0;
      end if;
    end if;
    if enrollment is not null and nullif(enrollment->>'maxSessionsOverride', '') is not null then
      base := greatest((enrollment->>'maxSessionsOverride')::int, 0);
      limited := true;
    end if;
    if not limited then return null; end if;
    return greatest(base, 0);
  end if;
  for entry in
    select e from public.clients c
    cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
    where c.profile_id = p_client and e->>'planId' = p_plan and coalesce(e->>'status', '') = 'active'
  loop
    entry_base := coalesce((plan->>'maxSessions')::int, 0);
    entry_limited := entry_base > 0;
    if nullif(entry->>'maxSessionsOverride', '') is not null then
      entry_base := greatest((entry->>'maxSessionsOverride')::int, 0);
      entry_limited := true;
    end if;
    if not entry_limited then
      saw_unlimited := true;
      continue;
    end if;
    total := total + greatest(entry_base, 0);
  end loop;
  if saw_unlimited then return null; end if;
  return greatest(total, 0);
end;
$$;

create or replace function public.sessions_consumed(p_client uuid, p_plan text)
returns integer language plpgsql stable security definer set search_path to 'public' as $$
declare
  n integer;
begin
  select count(*) into n
  from public.bookings b
  where b.client_id = p_client
    and b.cancelled_at is null
    and coalesce(b.is_physical_assessment, false) = false
    and b.attendance_status in ('checked-in', 'no-show')
    and coalesce(b.plan_id, '') not like 'single:%'
    and b.plan_id = p_plan;
  return coalesce(n, 0);
end;
$$;

create or replace function public.package_expiry_sessions_left(p_client uuid, p_plan text, p_elem jsonb)
returns integer language plpgsql stable as $$
declare
  plan jsonb;
  allowance integer;
begin
  select data into plan from public.membership_plans where id = p_plan;
  allowance := coalesce(nullif(p_elem->>'maxSessionsOverride', '')::integer, nullif(plan->>'maxSessions', '')::integer, 0);
  return greatest(allowance - coalesce(public.sessions_consumed(p_client, p_plan), 0), 0);
end;
$$;

create or replace function public.sync_one_fitness_badge()
returns trigger language plpgsql as $$
begin
  if new.membership_plan_id is not null then
    insert into public.merit_badges (client_id, badge_key, earned_method)
    values (new.profile_id, 'one_fitness', 'automatic')
    on conflict (client_id, badge_key) where revoked_at is null do nothing;
  else
    update public.merit_badges
       set revoked_at = now(), revoked_by_user_id = null
     where client_id = new.profile_id and badge_key = 'one_fitness' and revoked_at is null;
  end if;
  return new;
end;
$$;

create trigger trg_sync_one_fitness_badge_upd
  after update of membership_plan_id on public.clients
  for each row execute function public.sync_one_fitness_badge();

create or replace function public.gym_notice_plan_is_membership(p_plan text)
returns boolean language sql stable as $$
  select exists (
    select 1 from public.membership_plans m
    where m.id = p_plan and coalesce(m.data->>'kind', '') = 'membership'
  );
$$;

create or replace function public.gym_membership_cancel_notice()
returns trigger language plpgsql as $$
begin
  if public.gym_notice_plan_is_membership(old.membership_plan_id)
     and not public.gym_notice_plan_is_membership(new.membership_plan_id) then
    insert into public.gym_membership_pending (client_id, kind) values (new.profile_id, 'cancel');
  end if;
  return new;
end;
$$;

create trigger gym_membership_cancel_notice
  after update of membership_plan_id on public.clients
  for each row execute function public.gym_membership_cancel_notice();

-- Booking limit uses the live plan allowance. A used-up migration must not
-- change this result for two purchases of the same plan.
create or replace function public.enforce_client_session_allowance()
returns trigger language plpgsql as $$
declare
  allowance integer;
  used integer;
begin
  if new.plan_id is null or new.plan_id like 'single:%' then
    return new;
  end if;
  allowance := public.client_plan_allowance(new.client_id, new.plan_id);
  if allowance is null then
    return new;
  end if;
  used := public.sessions_consumed(new.client_id, new.plan_id);
  if used >= allowance and coalesce(new.attendance_status, '') not in ('early-cancel', 'late-cancel') then
    raise exception 'no sessions left';
  end if;
  return new;
end;
$$;

create trigger trg_enforce_client_session_allowance
  before insert on public.bookings
  for each row execute function public.enforce_client_session_allowance();
