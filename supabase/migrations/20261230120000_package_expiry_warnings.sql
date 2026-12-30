-- Pre-expiry warnings for packages that have a calendar end date.
--
-- Do not apply this to the live database until the owner says so.
-- Deploy package-expiry-warnings before the hourly timer can send mail.
-- Do not edit 20261228233000, 20261229201000, or the held migrations
-- 20261211120000_session_low_and_package_end.sql, the assessment gate,
-- or booking privacy.
--
-- The client is warned 7 days before endsAt, 1 day before, and on the
-- last usable day. The next-morning expired email stays as it is.
-- The owner does not get these warnings.
--
-- Warnings skip packages with no endsAt, 0 sessions left, or that are
-- already expired or ended. Day boundaries are America/Los_Angeles.
-- Each warning is one row per enrollment per kind.
--
-- Existing end dates are left as they are. Nothing here clears endsAt.
-- The expiry job still honors endsAt. Nothing here calls Stripe.

create table if not exists public.package_expiry_warning_log (
  client_id uuid not null references public.profiles (id) on delete cascade,
  plan_id text not null,
  enrollment_start date not null,
  kind text not null,
  plan_name text not null,
  ends_on date not null,
  sessions_remaining integer not null,
  title text not null,
  body text not null,
  email_sent_at timestamptz,
  push_sent_at timestamptz,
  created_at timestamptz not null default now(),
  primary key (client_id, plan_id, enrollment_start, kind),
  constraint package_expiry_warning_log_kind check (kind in ('7d', '1d', 'day_of'))
);

comment on table public.package_expiry_warning_log is
  'One pre-expiry warning per package purchase per kind. The Edge Function emails and pushes the client once.';

create index if not exists package_expiry_warning_log_unsent_idx
  on public.package_expiry_warning_log (created_at)
  where email_sent_at is null or push_sent_at is null;

alter table public.package_expiry_warning_log enable row level security;

revoke all on table public.package_expiry_warning_log from public, anon, authenticated;
grant all on table public.package_expiry_warning_log to service_role;
grant select on table public.package_expiry_warning_log to authenticated;

drop policy if exists package_expiry_warning_log_select on public.package_expiry_warning_log;
create policy package_expiry_warning_log_select
  on public.package_expiry_warning_log
  for select
  to authenticated
  using (client_id = (select auth.uid()));

create or replace function public.package_expiry_warning_kind(p_today date, p_ends date)
returns text
language sql
immutable
as $$
  select case
    when p_today is null or p_ends is null then null
    when p_ends - p_today = 7 then '7d'
    when p_ends - p_today = 1 then '1d'
    when p_ends - p_today = 0 then 'day_of'
    else null
  end;
$$;

revoke all on function public.package_expiry_warning_kind(date, date) from public, anon, authenticated;
grant execute on function public.package_expiry_warning_kind(date, date) to service_role;

create or replace function public.package_expiry_warning_copy(
  p_kind text,
  p_plan_name text,
  p_ends date,
  p_sessions integer
)
returns table(title text, body text)
language plpgsql
immutable
as $$
declare
  plan_name text := coalesce(nullif(trim(p_plan_name), ''), 'package');
  n integer := greatest(coalesce(p_sessions, 0), 0);
  word text := case when n = 1 then 'session' else 'sessions' end;
  pretty text := trim(to_char(p_ends, 'FMMonth FMDD, YYYY'));
begin
  if p_kind = '7d' then
    title := 'Package ends in 7 days';
    body := 'Your ' || plan_name || ' ends on ' || pretty || '. You have ' || n || ' ' || word
      || ' left. Use them before then, or renew if you''d like to keep going.';
  elsif p_kind = '1d' then
    title := 'Package ends tomorrow';
    body := 'Your ' || plan_name || ' ends tomorrow, ' || pretty || '. You have ' || n || ' ' || word
      || ' left. Book one if you can, or renew to keep going.';
  else
    title := 'Package ends today';
    body := 'Your ' || plan_name || ' ends today. You have ' || n || ' ' || word
      || ' left. Use them today, or renew to keep booking.';
  end if;
  return next;
end;
$$;

revoke all on function public.package_expiry_warning_copy(text, text, date, integer) from public, anon, authenticated;
grant execute on function public.package_expiry_warning_copy(text, text, date, integer) to service_role;

create or replace function public.queue_package_expiry_warnings(p_today date default null)
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  today date := coalesce(p_today, (timezone('America/Los_Angeles', now()))::date);
  client_row record;
  elem jsonb;
  plan jsonb;
  plan_kind text;
  warning text;
  ends date;
  start_on date;
  left_n integer;
  plan_name text;
  copy record;
  queued integer := 0;
  inserted integer;
  i integer;
  n integer;
begin
  for client_row in
    select c.profile_id, c.plans
    from public.clients c
  loop
    if jsonb_typeof(coalesce(client_row.plans, '[]'::jsonb)) <> 'array' then
      continue;
    end if;
    n := jsonb_array_length(client_row.plans);
    for i in 0 .. n - 1 loop
      elem := client_row.plans -> i;
      if coalesce(elem->>'status', '') <> 'active' then
        continue;
      end if;
      if coalesce(elem->>'endsAt', '') !~ '^\d{4}-\d{2}-\d{2}' then
        continue;
      end if;
      ends := left(elem->>'endsAt', 10)::date;
      warning := public.package_expiry_warning_kind(today, ends);
      if warning is null then
        continue;
      end if;
      select data into plan from public.membership_plans where id = elem->>'planId';
      plan_kind := coalesce(plan->>'kind', '');
      if plan_kind is distinct from 'package' then
        continue;
      end if;
      if coalesce(elem->>'startDate', '') !~ '^\d{4}-\d{2}-\d{2}' then
        continue;
      end if;
      start_on := left(elem->>'startDate', 10)::date;
      left_n := public.package_expiry_sessions_left(client_row.profile_id, elem->>'planId', elem);
      if coalesce(left_n, 0) <= 0 then
        continue;
      end if;
      plan_name := coalesce(nullif(plan->>'name', ''), 'package');
      select * into copy from public.package_expiry_warning_copy(warning, plan_name, ends, left_n);
      insert into public.package_expiry_warning_log (
        client_id, plan_id, enrollment_start, kind, plan_name, ends_on,
        sessions_remaining, title, body
      ) values (
        client_row.profile_id, elem->>'planId', start_on, warning, plan_name, ends,
        left_n, copy.title, copy.body
      )
      on conflict (client_id, plan_id, enrollment_start, kind) do nothing;
      get diagnostics inserted = row_count;
      if inserted > 0 then
        queued := queued + 1;
      end if;
    end loop;
  end loop;
  return queued;
end;
$$;

revoke all on function public.queue_package_expiry_warnings(date) from public, anon, authenticated;
grant execute on function public.queue_package_expiry_warnings(date) to service_role;

do $$
declare
  existing bigint;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and exists (select 1 from pg_extension where extname = 'pg_net') then
    select jobid into existing from cron.job where jobname = 'package-expiry-warnings';
    if existing is null then
      perform cron.schedule(
        'package-expiry-warnings',
        '22 * * * *',
        $cron$
        select net.http_post(
          url := 'https://rivhgutksyddeckieknc.supabase.co/functions/v1/package-expiry-warnings',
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
