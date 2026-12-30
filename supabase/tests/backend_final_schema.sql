-- Extra tables the remaining backend rows execute against. Local tests only.

alter table public.charges add column if not exists payment_method text;
alter table public.charges add column if not exists recorded_by uuid;
alter table public.charges add column if not exists idempotency_key text;

create table if not exists public.cash_purchase_receipts (
  idempotency_key text primary key,
  client_id uuid not null references public.profiles (id) on delete cascade,
  plan_id text,
  amount_cents integer not null,
  recorded_by uuid not null,
  granted boolean not null default false,
  charge_id uuid,
  result jsonb,
  created_at timestamptz not null default now()
);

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

create table if not exists public.coupons (
  id text primary key,
  data jsonb not null default '{}'::jsonb
);

create schema if not exists cron;
create table if not exists cron.job (
  jobid bigserial primary key,
  jobname text unique,
  schedule text,
  command text
);
create or replace function cron.schedule(job_name text, schedule text, command text)
returns bigint
language plpgsql
as $$
declare
  id bigint;
begin
  insert into cron.job (jobname, schedule, command)
  values (job_name, schedule, command)
  on conflict (jobname) do update set schedule = excluded.schedule, command = excluded.command
  returning jobid into id;
  return id;
end;
$$;
create or replace function cron.unschedule(job_id bigint)
returns boolean
language plpgsql
as $$
begin
  delete from cron.job where jobid = job_id;
  return true;
end;
$$;

create schema if not exists net;
create or replace function net.http_post(
  url text,
  headers jsonb default '{}'::jsonb,
  body jsonb default '{}'::jsonb,
  timeout_milliseconds integer default 5000
) returns bigint
language sql
as $$ select 1::bigint $$;

grant usage on schema cron to postgres, service_role;
grant usage on schema net to postgres, service_role;
grant usage on schema public to anon, authenticated, service_role;
grant all on all tables in schema public to service_role;
grant execute on all functions in schema public to service_role;
