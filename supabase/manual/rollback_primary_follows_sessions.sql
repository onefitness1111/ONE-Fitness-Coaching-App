-- Undo 20261230194500_primary_follows_sessions.sql.
begin;
-- Do not run this on the live database until the owner says so.
-- It removes the switch. It does not put back a primary that already moved,
-- and it does not change session counts, prices, or payments.

do $$
declare
  existing bigint;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    select jobid into existing from cron.job where jobname = 'sync-primary-membership';
    if existing is not null then
      perform cron.unschedule(existing);
    end if;
  end if;
end $$;

drop trigger if exists trg_sync_primary_on_client on public.clients;
drop trigger if exists trg_sync_primary_on_booking on public.bookings;

drop function if exists public.trg_sync_primary_on_client();
drop function if exists public.trg_sync_primary_on_booking();
drop function if exists public.sync_primary_memberships();
drop function if exists public.sync_primary_membership(uuid);
drop function if exists public.primary_access_used_counts(uuid);
drop function if exists public.primary_entry_sessions_left(uuid, jsonb, integer);
drop function if exists public.primary_access_frozen(jsonb, date);
drop function if exists public.primary_access_open(jsonb, date);
drop function if exists public.primary_switch_is_on();
drop function if exists public.sync_primary_membership_unlocked(uuid);
drop function if exists public.client_has_live_subscription(uuid);

drop table if exists public.primary_switch_errors;

update public.session_feature_flags
   set primary_switch_enabled = false
 where id;

-- Restore the gym-membership cancel note to the body that was live before
-- the switch. A slot change away from a membership queues the note again.
create or replace function public.gym_membership_cancel_notice()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  today date := (timezone('America/Los_Angeles', now()))::date;
  old_end date;
  new_end date;
  person text;
  was_membership boolean;
  is_membership boolean;
begin
  old_end := nullif(left(btrim(coalesce(old.membership_cancels_at::text, '')), 10), '')::date;
  new_end := nullif(left(btrim(coalesce(new.membership_cancels_at::text, '')), 10), '')::date;
  was_membership := public.gym_notice_plan_is_membership(old.membership_plan_id);
  is_membership := public.gym_notice_plan_is_membership(new.membership_plan_id);
  select p.name into person from public.profiles p where p.id = new.profile_id;

  if was_membership and is_membership and old_end is not null and new_end is null
     and new.membership_plan_id is not distinct from old.membership_plan_id then
    delete from public.gym_membership_pending
     where client_id = new.profile_id
       and kind = 'cancel';
    return new;
  end if;

  if is_membership and new_end is not null and old_end is distinct from new_end then
    perform public.gym_notice_queue_cancel(new.profile_id, person, new_end);
    return new;
  end if;

  if was_membership and not is_membership then
    if not exists (
      select 1 from public.gym_membership_pending q
      where q.client_id = new.profile_id and q.kind = 'cancel'
    ) then
      perform public.gym_notice_queue_cancel(new.profile_id, person, today);
    end if;
  end if;

  return new;
exception when others then
  return new;
end;
$$;

revoke all on function public.gym_membership_cancel_notice() from public, anon, authenticated;

create or replace function public.prevent_membership_self_grant()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  new_plan_price integer;
begin
  if auth.role() = 'service_role' or public.current_user_role() in ('coach', 'owner') then
    return new;
  end if;

  if new.stripe_customer_id is distinct from old.stripe_customer_id then
    new.stripe_customer_id := old.stripe_customer_id;
  end if;
  if new.stripe_subscription_id is distinct from old.stripe_subscription_id then
    new.stripe_subscription_id := old.stripe_subscription_id;
  end if;

  if new.has_outstanding_balance is distinct from old.has_outstanding_balance then
    new.has_outstanding_balance := old.has_outstanding_balance;
  end if;
  if new.outstanding_balance_cents is distinct from old.outstanding_balance_cents then
    new.outstanding_balance_cents := old.outstanding_balance_cents;
  end if;
  if new.outstanding_invoice_id is distinct from old.outstanding_invoice_id then
    new.outstanding_invoice_id := old.outstanding_invoice_id;
  end if;
  if new.outstanding_invoice_url is distinct from old.outstanding_invoice_url then
    new.outstanding_invoice_url := old.outstanding_invoice_url;
  end if;
  if new.outstanding_since is distinct from old.outstanding_since then
    new.outstanding_since := old.outstanding_since;
  end if;

  if new.plans is distinct from old.plans then
    new.plans := old.plans;
  end if;

  if new.membership_plan_id is distinct from old.membership_plan_id then
    select coalesce((data->>'priceCents')::integer, 0) into new_plan_price
      from public.membership_plans where id = new.membership_plan_id;

    if old.stripe_subscription_id is not null or coalesce(new_plan_price, 0) > 0 then
      new.membership_plan_id := old.membership_plan_id;
    end if;
  end if;

  return new;
end;
$$;

revoke all on function public.prevent_membership_self_grant() from public, anon, authenticated;

notify pgrst, 'reload schema';

commit;
