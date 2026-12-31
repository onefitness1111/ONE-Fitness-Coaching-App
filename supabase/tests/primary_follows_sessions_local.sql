-- Local check for 20261230194500_primary_follows_sessions.sql.
-- Never run against the live project.
-- Uses a throwaway database and a copy of the live session helpers.
\set ON_ERROR_STOP 1

create schema if not exists auth;
create or replace function auth.uid() returns uuid
language sql stable as $$ select null::uuid $$;

do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
do $$ begin create role anon; exception when duplicate_object then null; end $$;
do $$ begin create role service_role; exception when duplicate_object then null; end $$;

create table public.profiles (
  id uuid primary key,
  name text
);
create table public.membership_plans (
  id text primary key,
  data jsonb
);
create table public.clients (
  profile_id uuid primary key references public.profiles(id),
  plans jsonb not null default '[]'::jsonb,
  membership_plan_id text,
  stripe_subscription_id text,
  session_count_override integer,
  session_count_override_month text,
  membership_paused boolean not null default false,
  membership_freeze_ends_at date,
  billing_anchor_day integer,
  has_outstanding_balance boolean not null default false,
  membership_cancels_at date
);
create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  client_id uuid,
  date date,
  slot_min int,
  plan_id text,
  attendance_status text,
  cancelled_at timestamptz,
  is_physical_assessment boolean default false
);
create table public.gym_membership_pending (
  client_id uuid,
  kind text
);

create or replace function public.gym_notice_plan_is_membership(p_plan text)
returns boolean language sql stable as $$
  select exists (
    select 1 from public.membership_plans m
    where m.id = p_plan and coalesce(m.data->>'kind', '') = 'membership'
  );
$$;

create or replace function public.gym_notice_queue_cancel(p_client uuid, p_name text, p_end date)
returns void language plpgsql as $$
begin
  insert into public.gym_membership_pending (client_id, kind) values (p_client, 'cancel');
end;
$$;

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

-- Live cancel-notice behavior before this change, so the replacement can be checked.
create or replace function public.gym_membership_cancel_notice()
returns trigger language plpgsql as $$
begin
  return new;
end;
$$;
create trigger gym_membership_cancel_notice
  after update of membership_cancels_at, membership_plan_id on public.clients
  for each row execute function public.gym_membership_cancel_notice();

\i supabase/migrations/20261230194500_primary_follows_sessions.sql
update public.session_feature_flags set primary_switch_enabled = true;

insert into public.membership_plans (id, data) values
  ('pack20', '{"kind":"package","name":"20","maxSessions":20}'),
  ('pack36', '{"kind":"package","name":"36","maxSessions":36}'),
  ('pack8', '{"kind":"package","name":"8","maxSessions":8}'),
  ('mem8', '{"kind":"membership","name":"8","maxSessions":8}'),
  ('unlimited', '{"kind":"membership","name":"Gym","maxSessions":0}'),
  ('program', '{"kind":"program","name":"Program","maxSessions":0}');

create or replace function public.expect(p_ok boolean, p_label text)
returns void language plpgsql as $$
begin
  if not p_ok then
    raise exception 'FAILED: %', p_label;
  end if;
  raise notice 'ok %', p_label;
end;
$$;

create or replace function public.primary_of(p_client uuid)
returns text language sql as $$
  select e->>'entryId'
  from public.clients c
  cross join lateral jsonb_array_elements(c.plans) e
  where c.profile_id = p_client
    and coalesce((e->>'primary')::boolean, false)
  limit 1;
$$;

create or replace function public.slot_of(p_client uuid)
returns text language sql as $$
  select membership_plan_id from public.clients where profile_id = p_client;
$$;

create or replace function public.override_of(p_client uuid, p_entry text)
returns text language sql as $$
  select e->>'maxSessionsOverride'
  from public.clients c
  cross join lateral jsonb_array_elements(c.plans) e
  where c.profile_id = p_client and e->>'entryId' = p_entry;
$$;

-- Shared ids
-- c1 purchase path, c2 check-in, c3 no-show, c4 manual remaining,
-- c5 expiry, c6 keep primary with sessions, c7 several qualify,
-- c8 unlimited, c9 frozen, c10 refill, c11 bank processing,
-- c12 undo check-in, c13 owner chooses empty, c14 program ignored,
-- c15 #157-style ended status, c16 counts unchanged, c17 notice

insert into public.profiles (id, name)
select ('00000000-0000-0000-0000-0000000000' || lpad(g::text, 2, '0'))::uuid, 'C' || g
from generate_series(1, 17) g;

insert into public.clients (profile_id, plans, membership_plan_id)
select id, '[]'::jsonb, null from public.profiles;

-- 1. Card/cash/free/staff purchase: empty primary, new package arrives.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-11-08","entryId":"old20","primary":true,"maxSessionsOverride":0},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"new36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000001';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000001') = 'new36', 'purchase moves primary to the package with sessions');
select public.expect(public.slot_of('00000000-0000-0000-0000-000000000001') = 'pack36', 'purchase keeps membership_plan_id with the primary');
select public.expect(public.override_of('00000000-0000-0000-0000-000000000001', 'new36') = '36', 'purchase does not change the new session count');
select public.expect(
  (select e->>'status' from public.clients c, jsonb_array_elements(c.plans) e
    where c.profile_id = '00000000-0000-0000-0000-000000000001' and e->>'entryId' = 'old20') = 'active',
  'empty package stays active'
);

-- Cash, free, and staff grants write the same plans row. A cash purchase
-- that is still inside its paid period is an open entry with sessions.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-11-08","entryId":"cash20","primary":true,"maxSessionsOverride":0},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"cash36","maxSessionsOverride":36,"paymentMethod":"cash","cashReceiptKey":"cash-1"}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000001';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000001') = 'cash36', 'cash purchase moves primary to the package with sessions');

update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-11-08","entryId":"free20","primary":true,"maxSessionsOverride":0},
    {"planId":"pack8","status":"active","startDate":"2026-12-30","entryId":"free8","maxSessionsOverride":8}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000001';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000001') = 'free8', 'free or staff grant moves primary to the package with sessions');

-- 2. Check-in uses the last session on the primary.
update public.clients set
  membership_plan_id = 'pack8',
  plans = '[
    {"planId":"pack8","status":"active","startDate":"2026-12-01","entryId":"p8","primary":true,"maxSessionsOverride":1},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"s36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000002';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000002') = 'p8', 'primary with a session stays');
insert into public.bookings (client_id, date, slot_min, plan_id, attendance_status)
values ('00000000-0000-0000-0000-000000000002', timezone('America/Los_Angeles', now())::date, 600, 'pack8', 'checked-in');
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000002') = 's36', 'check-in that empties the primary switches');

-- 3. No-show uses a session the same way.
update public.clients set
  membership_plan_id = 'pack8',
  plans = '[
    {"planId":"pack8","status":"active","startDate":"2026-12-01","entryId":"n8","primary":true,"maxSessionsOverride":1},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"n36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000003';
insert into public.bookings (client_id, date, slot_min, plan_id, attendance_status)
values ('00000000-0000-0000-0000-000000000003', timezone('America/Los_Angeles', now())::date, 600, 'pack8', 'no-show');
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000003') = 'n36', 'no-show that empties the primary switches');

-- 4. Manual remaining-session adjustment to 0.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"m20","primary":true,"maxSessionsOverride":4},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"m36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000004';
update public.clients set plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"m20","primary":true,"maxSessionsOverride":0},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"m36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000004';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000004') = 'm36', 'setting remaining sessions to 0 switches');
select public.expect(public.override_of('00000000-0000-0000-0000-000000000004', 'm36') = '36', 'manual adjustment switch leaves the other count');

-- 5. Expiry marks the primary expired.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"e20","primary":true,"maxSessionsOverride":5,"endsAt":"2026-12-20"},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"e36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000005';
update public.clients set plans = '[
    {"planId":"pack20","status":"expired","startDate":"2026-12-01","entryId":"e20","maxSessionsOverride":0,"endsAt":"2026-12-20"},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"e36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000005';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000005') = 'e36', 'expiry of the primary switches');

-- 6. Do not override a primary that still has sessions.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"k20","primary":true,"maxSessionsOverride":2},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"k36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000006';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000006') = 'k20', 'primary with sessions is not overridden');

-- 7. Several qualify: unfrozen membership beats a newer package; oldest package otherwise.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"q20","primary":true,"maxSessionsOverride":0},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"q36","maxSessionsOverride":36},
    {"planId":"pack8","status":"active","startDate":"2026-12-10","entryId":"q8","maxSessionsOverride":8},
    {"planId":"mem8","status":"active","startDate":"2026-12-15","entryId":"qmem","maxSessionsOverride":8,
      "billingPeriodStart":"2026-12-01","billingPeriodEnd":"2027-01-01"}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000007';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000007') = 'qmem', 'membership with sessions wins over packages');

-- 8. Unlimited plan counts as having sessions.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"u20","primary":true,"maxSessionsOverride":0},
    {"planId":"unlimited","status":"active","startDate":"2026-12-02","entryId":"ugym"}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000008';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000008') = 'ugym', 'unlimited plan can become primary');

-- 9. Frozen membership is skipped while an unfrozen package has sessions.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"f20","primary":true,"maxSessionsOverride":0},
    {"planId":"mem8","status":"active","startDate":"2026-11-01","entryId":"fmem","maxSessionsOverride":8,
      "heldSessions":4,"heldFrom":"2026-12-01","heldUntil":"2027-02-01","frozenFrom":"2026-12-01",
      "billingPeriodStart":"2026-12-01","billingPeriodEnd":"2027-01-01"},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"f36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000009';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000009') = 'f36', 'frozen membership is not chosen over an open package');

-- 10. Membership refill: used sessions sit in the previous period.
update public.clients set
  membership_plan_id = 'mem8',
  plans = '[
    {"planId":"mem8","status":"active","startDate":"2026-11-01","entryId":"rmem","primary":true,"maxSessionsOverride":1,
      "billingPeriodStart":"2026-12-21","billingPeriodEnd":"2027-01-21"},
    {"planId":"pack36","status":"active","startDate":"2026-12-02","entryId":"r36","maxSessionsOverride":0}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000010';
insert into public.bookings (client_id, date, slot_min, plan_id, attendance_status)
values ('00000000-0000-0000-0000-000000000010', '2026-12-10', 600, 'mem8', 'checked-in');
-- The check-in is outside the current paid window, so the membership has refilled.
select public.sync_primary_membership('00000000-0000-0000-0000-000000000010');
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000010') = 'rmem', 'refilled membership stays or returns as primary');

-- 11. Processing bank payment is an open entry with sessions.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"b20","primary":true,"maxSessionsOverride":0},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"b36","maxSessionsOverride":36,
      "bankPaymentStatus":"processing","paymentIntentId":"pi_bank"}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000011';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000011') = 'b36', 'processing bank purchase can become primary');

-- 12. Undo check-in returns the session. Empty other primary should yield.
update public.clients set
  membership_plan_id = 'pack36',
  plans = '[
    {"planId":"pack8","status":"active","startDate":"2026-12-01","entryId":"z8","maxSessionsOverride":1},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"z36","primary":true,"maxSessionsOverride":0}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000012';
insert into public.bookings (id, client_id, date, slot_min, plan_id, attendance_status)
values ('10000000-0000-0000-0000-000000000012', '00000000-0000-0000-0000-000000000012',
        timezone('America/Los_Angeles', now())::date, 600, 'pack8', 'checked-in');
-- pack8 is now empty too, primary stays on the empty 36.
update public.bookings set attendance_status = null
where id = '10000000-0000-0000-0000-000000000012';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000012') = 'z8', 'undoing a check-in can move primary back to the entry that has the session');

-- 13. Owner manually chooses the empty entry.
update public.clients set
  membership_plan_id = 'pack36',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"o20","maxSessionsOverride":0},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"o36","primary":true,"maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000013';
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"o20","primary":true,"maxSessionsOverride":0},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"o36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000013';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000013') = 'o36', 'choosing an empty primary moves back to the entry with sessions');

-- 14. A program is ignored.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"g20","primary":true,"maxSessionsOverride":0},
    {"planId":"program","status":"active","startDate":"2026-12-02","entryId":"gprog"},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"g36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000014';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000014') = 'g36', 'program is not chosen as the session primary');

-- 15. Used-up end from the undeployed migration: status ended, no extra tables required.
select public.expect(to_regclass('public.package_end_schedules') is null, 'works without the used-up package tables');
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-12-01","entryId":"d20","primary":true,"maxSessionsOverride":0},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"d36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000015';
update public.clients set plans = '[
    {"planId":"pack20","status":"ended","startDate":"2026-12-01","entryId":"d20","maxSessionsOverride":0},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"d36","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000015';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000015') = 'd36', 'ending the empty package switches primary');

-- 16. Switch does not change session counts or drop payment fields.
update public.clients set
  membership_plan_id = 'pack20',
  plans = '[
    {"planId":"pack20","status":"active","startDate":"2026-11-08","entryId":"c20","primary":true,"maxSessionsOverride":9,"priceCents":100},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"c36","maxSessionsOverride":36,"priceCents":200,"paymentIntentId":"pi_keep"}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000016';
select public.expect(public.override_of('00000000-0000-0000-0000-000000000016', 'c20') = '9', 'old override stays');
select public.expect(public.override_of('00000000-0000-0000-0000-000000000016', 'c36') = '36', 'new override stays 36');
select public.expect(
  (select e->>'paymentIntentId' from public.clients c, jsonb_array_elements(c.plans) e
    where c.profile_id = '00000000-0000-0000-0000-000000000016' and e->>'entryId' = 'c36') = 'pi_keep',
  'payment id is kept'
);
select public.expect(
  (select e->>'priceCents' from public.clients c, jsonb_array_elements(c.plans) e
    where c.profile_id = '00000000-0000-0000-0000-000000000016' and e->>'entryId' = 'c36') = '200',
  'price is kept'
);

-- 17. Moving the slot from a membership that is still held does not queue a cancel note.
update public.clients set
  membership_plan_id = 'mem8',
  plans = '[
    {"planId":"mem8","status":"active","startDate":"2026-11-01","entryId":"smem","primary":true,"maxSessionsOverride":0,
      "billingPeriodStart":"2026-12-01","billingPeriodEnd":"2027-01-01"},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"s36b","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000017';
insert into public.bookings (client_id, date, slot_min, plan_id, attendance_status)
values ('00000000-0000-0000-0000-000000000017', '2026-12-15', 600, 'mem8', 'checked-in');
select public.sync_primary_membership('00000000-0000-0000-0000-000000000017');
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000017') = 's36b', 'empty membership yields to the package');
select public.expect(
  not exists (select 1 from public.gym_membership_pending where client_id = '00000000-0000-0000-0000-000000000017'),
  'switch does not queue a membership cancel note'
);

-- Grants: anon and authenticated cannot execute the switch.
select public.expect(
  not has_function_privilege('anon', 'public.sync_primary_membership(uuid)', 'execute'),
  'anon cannot execute sync'
);
select public.expect(
  not has_function_privilege('authenticated', 'public.sync_primary_membership(uuid)', 'execute'),
  'authenticated cannot execute sync'
);

-- A live slot subscription stays on the billed membership. Display primary
-- can still move to the package that has sessions.
update public.clients set
  membership_plan_id = 'mem8',
  stripe_subscription_id = 'sub_live',
  plans = '[
    {"planId":"mem8","status":"active","startDate":"2026-12-01","entryId":"live-mem","subscriptionId":"sub_live","primary":true,"maxSessionsOverride":0},
    {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"open-pkg","maxSessionsOverride":36}
  ]'::jsonb
where profile_id = '00000000-0000-0000-0000-000000000017';
select public.sync_primary_membership('00000000-0000-0000-0000-000000000017');
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000017') = 'open-pkg', 'billed membership yields display primary to the package');
select public.expect(public.slot_of('00000000-0000-0000-0000-000000000017') = 'mem8', 'billed membership keeps membership_plan_id');
select public.expect(
  (select stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-000000000017') = 'sub_live',
  'billed membership keeps the slot subscription'
);

select 'all primary-session checks passed' as result;
