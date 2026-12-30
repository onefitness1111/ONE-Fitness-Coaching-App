-- Undo 20261230190000_package_entry_session_count.sql.
-- Do not run this on the live database until the owner says so.
-- Restore the saved live bodies of sessions_consumed and
-- sessions_toward_booking_limit after this file if those functions were replaced.
-- This file drops the new assignment objects. It does not rewrite clients.plans.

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
drop function if exists public.client_has_other_sessions(uuid, text);
drop function if exists public.session_entry_counts(uuid);
drop function if exists public.session_entry_key(jsonb, integer);
drop function if exists public.package_booking_counts_now(uuid, text, uuid);
drop function if exists public.package_entry_match_key(jsonb, integer);
drop function if exists public.dismiss_package_renewal(text, date, text, text);

drop table if exists public.session_remaining_rpc_guard;
drop table if exists public.package_booking_entries;

-- Two purchases can share a plan and start date. Keep one notice per old key
-- before restoring the old unique constraint.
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
