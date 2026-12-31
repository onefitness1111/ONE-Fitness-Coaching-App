-- Extra tables and columns the billing handlers read. Local tests only.

alter table public.clients add column if not exists balance_cents integer;
alter table public.clients add column if not exists redeem_points_next_renewal boolean default false;
alter table public.clients add column if not exists referred_by_trainer_id uuid;
alter table public.clients add column if not exists pending_plan_price_id text;
alter table public.clients add column if not exists membership_paused_days integer default 0;

alter table public.package_renewal_charges add column if not exists offer text;
alter table public.package_renewal_charges add column if not exists payment_intent_id text;
alter table public.package_renewal_charges add column if not exists amount_cents integer;
alter table public.package_renewal_charges add column if not exists attempt integer not null default 1;

create table if not exists public.platform_settings (
  id text primary key,
  data jsonb not null default '{}'::jsonb
);
create table if not exists public.waiver_docs (
  id text primary key,
  data jsonb not null default '{}'::jsonb
);
create table if not exists public.charges (
  id uuid primary key default gen_random_uuid(),
  client_id uuid,
  client_name text,
  type text,
  date date,
  at text,
  amount numeric,
  category text,
  description text,
  plan_id text,
  plan_name text,
  stripe_payment_intent_id text
);
create table if not exists public.device_tokens (
  token text primary key,
  profile_id uuid
);
create table if not exists public.stripe_processed_events (
  id text primary key
);
create table if not exists public.points_ledger (
  id uuid primary key default gen_random_uuid(),
  client_id uuid,
  amount integer,
  type text,
  source text,
  source_ref_id text,
  voided_by_ledger_id uuid,
  reason text,
  created_at timestamptz not null default now()
);

create or replace function public.cron_vault_secret()
returns text
language sql
stable
as $$ select 'billing-cron-secret'::text $$;

alter role service_role bypassrls;
grant usage on schema public to anon, authenticated, service_role;
grant all on all tables in schema public to service_role;
grant execute on function public.cron_vault_secret() to service_role;

insert into public.platform_settings (id, data)
values ('global', '{"packageRenewal":{"enabled":true,"percent":5,"sessionsLeft":8}}'::jsonb)
on conflict (id) do update set data = excluded.data;
