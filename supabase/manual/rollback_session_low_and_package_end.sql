-- Undo 20261230220000_session_low_and_package_end.sql.
-- Do not run this on the live database until the owner says so.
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

drop trigger if exists trg_clients_session_state on public.clients;
drop trigger if exists trg_bookings_session_state on public.bookings;
drop trigger if exists trg_session_feature_flags on public.session_feature_flags;

drop function if exists public.trg_clients_session_state();
drop function if exists public.trg_bookings_session_state();
drop function if exists public.trg_session_feature_flags();
drop function if exists public.scan_session_alerts();
drop function if exists public.apply_due_package_ends();
drop function if exists public.refresh_client_session_state(uuid);
drop function if exists public.package_end_label(uuid, text);
drop function if exists public.latest_plan_session_adjustment(uuid, text);
drop function if exists public.dismiss_session_notice(text, date, text);
drop function if exists public.dismiss_session_notice(text, date, text, text);

drop table if exists public.session_alert_outbox;
drop table if exists public.package_end_schedules;
drop table if exists public.plan_session_adjustments;

update public.session_feature_flags
   set session_low_alerts_enabled = false
 where id;
