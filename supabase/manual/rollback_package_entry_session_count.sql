-- Undo 20261230190000_package_entry_session_count.sql.
begin;
-- Purchase identity lives in that counting migration. Legacy plans are not rewritten.
-- Do not run this on the live database until the owner says so.
-- Attribution rows and notice history are archived, not deleted.
-- Restore the saved live bodies of sessions_consumed and
-- sessions_toward_booking_limit after this file if those functions were replaced.

do $$
declare
  existing bigint;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    select jobid into existing from cron.job where jobname = 'repair-package-booking-entries';
    if existing is not null then
      perform cron.unschedule(existing);
    end if;
  end if;
end $$;

create table if not exists public.package_purchase_archive (
  archived_at timestamptz not null default now(),
  kind text not null,
  payload jsonb not null
);
alter table public.package_purchase_archive enable row level security;
revoke all on table public.package_purchase_archive from public, anon, authenticated;
grant all on table public.package_purchase_archive to service_role;

insert into public.package_purchase_archive (kind, payload)
select 'package_booking_entries', to_jsonb(a)
from public.package_booking_entries a;

insert into public.package_purchase_archive (kind, payload)
select 'client_notices', to_jsonb(n)
from public.client_notices n
where n.entry_key is not null and n.entry_key <> '';

drop trigger if exists trg_a_assign_package_booking on public.bookings;
drop trigger if exists trg_assign_package_booking on public.bookings;
drop trigger if exists dismiss_prior_package_renewal_notices on public.clients;
drop trigger if exists guard_plan_session_override on public.clients;

drop function if exists public.trg_assign_package_booking();
drop function if exists public.dismiss_prior_package_renewal_notices();
drop function if exists public.guard_plan_session_override();
drop function if exists public.set_entry_sessions_remaining(uuid, text, integer);
drop function if exists public.client_session_counts(uuid);
drop function if exists public.repair_package_booking_entries();
drop function if exists public.assign_package_booking(uuid);
drop function if exists public.backfill_package_booking_entries();
drop function if exists public.backfill_plan_entry_ids();
drop function if exists public.client_has_other_sessions(uuid, text);
drop function if exists public.session_entry_counts(uuid);
drop function if exists public.session_entry_key(jsonb, integer);
drop function if exists public.package_booking_counts_now(uuid, text, uuid);
drop function if exists public.package_entry_match_key(jsonb, integer);
drop function if exists public.resolve_purchase_index(jsonb, text);
drop function if exists public.resolve_purchase_key(jsonb, text);
drop function if exists public.purchase_subscription_id(uuid, text);
drop function if exists public.patch_plan_entry(uuid, text, jsonb, text[]);
drop function if exists public.append_plan_entry(uuid, jsonb);
drop function if exists public.replace_client_plans_locked(uuid, jsonb, jsonb, jsonb);
drop function if exists public.package_booking_reconciliation(uuid);
drop function if exists public.dismiss_package_renewal(text, date, text, text);
drop function if exists public.resolve_client_purchase_index(uuid, text);
drop function if exists public.sync_purchase_identities(uuid);
drop function if exists public.purchase_fingerprint(jsonb, integer);
drop function if exists public.session_entry_bank_processing(uuid, jsonb);
drop function if exists public.package_booking_counts_now(uuid, text, uuid);

-- The counting migration replaced these. Put back bodies that do not call
-- the functions dropped above.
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

create or replace function public.sessions_toward_booking_limit(p_client uuid, p_plan text, p_except uuid)
returns integer language plpgsql stable security definer set search_path to 'public' as $$
declare
  n integer;
begin
  select count(*) into n
  from public.bookings b
  where b.client_id = p_client
    and (p_except is null or b.id is distinct from p_except)
    and b.cancelled_at is null
    and coalesce(b.is_physical_assessment, false) = false
    and coalesce(b.attendance_status, '') not in ('early-cancel', 'late-cancel')
    and coalesce(b.plan_id, '') not like 'single:%'
    and b.plan_id = p_plan;
  return coalesce(n, 0);
end;
$$;

-- Keep the assignment table. The live app after rollback ignores it, and
-- a later reapply must not reassign sessions that were already counted.
revoke all on table public.package_booking_entries from public, anon, authenticated;
grant select on table public.package_booking_entries to service_role;

drop table if exists public.session_remaining_rpc_guard;

-- The old unique constraint cannot hold two purchase-scoped notices.
-- Archive the extras and leave the rows in place only when the old key
-- is unique. Duplicate purchase notices stay archived and are removed
-- from the live table only after the archive insert above.
delete from public.client_notices n
 where n.id in (
   select id from (
     select id,
            row_number() over (
              partition by client_id, kind, plan_id, enrollment_start
              order by dismissed_at desc nulls last, created_at desc, id desc
            ) as rn
     from public.client_notices
   ) ranked
   where rn > 1
 );

alter table public.client_notices drop constraint if exists client_notices_one;
alter table public.client_notices drop constraint if exists client_notices_client_id_kind_plan_id_enrollment_start_key;
alter table public.client_notices drop constraint if exists client_notices_client_id_kind_plan_id_enrollment_start_entry_key;
alter table public.client_notices
  add constraint client_notices_one unique (client_id, kind, plan_id, enrollment_start);

create or replace function public.dismiss_package_renewal(
  p_plan text,
  p_start date,
  p_kind text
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

  insert into public.client_notices (
    client_id, kind, plan_id, enrollment_start, title, body, forfeited, dismissed_at
  ) values (
    me,
    p_kind,
    p_plan,
    p_start,
    case when lose then 'Renew now at ' || pct::text || '% off' else 'Renew now' end,
    case when lose
      then 'The ' || pct::text || '% renewal discount on this package has been given up.'
      else 'Renewal reminder closed.'
    end,
    lose,
    now()
  )
  on conflict (client_id, kind, plan_id, enrollment_start) do update set
    dismissed_at = now(),
    forfeited = client_notices.forfeited or excluded.forfeited;
end;
$$;

revoke all on function public.dismiss_package_renewal(text, date, text) from public, anon;
grant execute on function public.dismiss_package_renewal(text, date, text) to authenticated, service_role;

commit;
