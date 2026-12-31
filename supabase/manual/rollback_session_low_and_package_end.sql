-- Undo 20261230220000_session_low_and_package_end.sql.
begin;
-- Do not run this on the live database until the owner says so.
-- Removal schedules, alert deliveries, and adjustment history are archived.
-- A package already marked ended stays ended. Set it back to active if needed.
-- This does not restore a patched package-renewal-alerts deployment.

do $$
declare
  existing bigint;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    select jobid into existing from cron.job where jobname = 'session-low-alerts';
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
select 'package_end_schedules', to_jsonb(s) from public.package_end_schedules s;

insert into public.package_purchase_archive (kind, payload)
select 'plan_session_adjustments', to_jsonb(a) from public.plan_session_adjustments a;

insert into public.package_purchase_archive (kind, payload)
select 'session_alert_outbox', to_jsonb(o) from public.session_alert_outbox o;

do $$
begin
  if to_regclass('public.session_alert_deliveries') is not null then
    insert into public.package_purchase_archive (kind, payload)
    select 'session_alert_deliveries', to_jsonb(d) from public.session_alert_deliveries d;
  end if;
end $$;

drop trigger if exists trg_clients_session_state on public.clients;
drop trigger if exists trg_bookings_session_state on public.bookings;
drop trigger if exists trg_session_feature_flags on public.session_feature_flags;

drop function if exists public.trg_clients_session_state();
drop function if exists public.trg_bookings_session_state();
drop function if exists public.trg_session_feature_flags();
drop function if exists public.scan_session_alerts();
drop function if exists public.apply_due_package_ends();
drop function if exists public.end_package_purchase(uuid, text);
drop function if exists public.refresh_client_session_state(uuid);
drop function if exists public.package_end_label(uuid, text);
drop function if exists public.latest_plan_session_adjustment(uuid, text);
drop function if exists public.dismiss_session_notice(text, date, text);
drop function if exists public.dismiss_session_notice(text, date, text, text);
drop function if exists public.package_end_removal_is_on();
drop function if exists public.session_alert_outbox_claimed(uuid, text, text, text);
drop function if exists public.promote_after_package_end(uuid);
drop function if exists public.claim_session_alert_delivery(uuid, text, text, text, text, uuid);
drop function if exists public.session_alert_coach_ids(uuid);
drop function if exists public.session_low_alerts_are_on();
drop function if exists public.sessions_remaining(uuid, text);
drop function if exists public.membership_refill_label(uuid, text);
drop function if exists public.mark_enrollment_ended(jsonb, text, date, text);
drop function if exists public.mark_enrollment_ended(jsonb, text, date);
drop function if exists public.session_alert_skip_repeat_low_email();
drop function if exists public.schedule_session_low_alerts();
drop function if exists public.log_plan_session_adjustments(public.clients, public.clients);

drop table if exists public.session_alert_deliveries;
drop table if exists public.session_alert_outbox;
drop table if exists public.package_end_schedules;
drop table if exists public.plan_session_adjustments;

update public.session_feature_flags
   set session_low_alerts_enabled = false
 where id;

do $$
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'session_feature_flags'
      and column_name = 'package_end_removal_enabled'
  ) then
    update public.session_feature_flags set package_end_removal_enabled = false where id;
  end if;
end $$;

commit;
