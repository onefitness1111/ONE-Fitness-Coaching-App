-- Faithful local copy of the live clients and bookings triggers.
-- Never run against the live project.
\set ON_ERROR_STOP 1

create schema if not exists auth;
create schema if not exists extensions;
create or replace function extensions.digest(bytea, text) returns bytea language sql immutable as $$ select decode(md5($1), 'hex') $$;
create or replace function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
create or replace function auth.role() returns text language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claim.role', true), ''), 'service_role') $$;

do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
do $$ begin create role anon; exception when duplicate_object then null; end $$;
do $$ begin create role service_role; exception when duplicate_object then null; end $$;

-- Production default privileges: new functions and tables are granted to anon and authenticated.
alter default privileges in schema public grant execute on functions to anon, authenticated;
alter default privileges in schema public grant all on tables to anon, authenticated;

create table public.profiles (id uuid primary key, role text, name text, deleted_at timestamptz);
create table public.membership_plans (id text primary key, data jsonb);
create table public.platform_settings (id text primary key, data jsonb);
create table public.clients (
  profile_id uuid primary key references public.profiles(id),
  plans jsonb not null default '[]'::jsonb,
  membership_plan_id text,
  session_count_override integer,
  session_count_override_month text,
  membership_paused boolean not null default false,
  membership_paused_at date,
  membership_paused_days integer,
  membership_freeze_ends_at date,
  booking_restricted_reason text,
  booking_restricted_at timestamptz,
  pending_plan_id text,
  pending_plan_effective_at date,
  billing_anchor_day integer,
  has_outstanding_balance boolean not null default false,
  membership_cancels_at date,
  balance_cents integer not null default 0,
  booking_restricted boolean not null default false,
  grace_booking_used boolean not null default false,
  billing_address jsonb,
  stripe_customer_id text,
  stripe_subscription_id text,
  stripe_schedule_id text,
  pending_plan_price_id text,
  outstanding_balance_cents integer,
  outstanding_invoice_id text,
  outstanding_invoice_url text,
  outstanding_since timestamptz,
  sms_invite_sent_at timestamptz,
  sms_invite_text text,
  sms_declined_at timestamptz,
  sms_opt_in boolean
);
create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  client_id uuid,
  trainer_id uuid,
  date date,
  slot_min int,
  duration_min int default 60,
  session_type text,
  discipline text,
  plan_id text,
  attendance_status text,
  attendance_marked_at timestamptz,
  cancelled_at timestamptz,
  is_physical_assessment boolean default false,
  overridden_by text,
  cancellation_scope text,
  updated_at timestamptz
);
create table public.gym_membership_pending (
  id uuid primary key default gen_random_uuid(),
  client_id uuid,
  client_name text,
  kind text,
  ends_on date,
  created_at timestamptz default now()
);
create table public.client_notices (
  id uuid primary key default gen_random_uuid(),
  client_id uuid, kind text, plan_id text, title text, body text,
  dismissed_at timestamptz, created_at timestamptz default now()
);
create table public.activity_log (
  id uuid primary key default gen_random_uuid(),
  at timestamptz default now(), actor_id uuid, actor_name text, action text,
  entity text, entity_id text, subject text, summary text, details jsonb
);
create table public.merit_badges (
  id uuid primary key default gen_random_uuid(),
  client_id uuid, badge_key text, earned_method text, revoked_at timestamptz, revoked_by_user_id uuid
);
create unique index merit_badges_client_badge_active_uniq on public.merit_badges (client_id, badge_key) where revoked_at is null;
create table public.charges (
  id uuid primary key default gen_random_uuid(),
  client_id uuid, amount numeric, booking_id uuid
);
create table public.client_balance_ledger (
  id uuid primary key default gen_random_uuid(),
  client_id uuid, fee_type text, amount_cents integer, delta_cents integer,
  created_by uuid, status text, related_at timestamptz, description text
);
create table public.single_session_credits (
  id uuid primary key default gen_random_uuid(),
  client_id uuid, booking_id uuid, status text
);
create table public.text_booking_offers (
  id uuid primary key default gen_random_uuid(),
  client_id uuid, status text, resolved_at timestamptz, outcome text
);
create table public.client_records (profile_id uuid primary key, data jsonb);
create table public.waiver_docs (id text primary key, data jsonb);
create table public.waiver_signatures (client_id uuid, doc_id text, document_version_hash text);
create table public.attendance_emails (id uuid primary key default gen_random_uuid(), booking_id uuid);
create table public.device_tokens (id uuid primary key default gen_random_uuid(), user_id uuid);

-- Helpers the live triggers call. Bodies that only gate a path return the
-- safe "do nothing" result so a check-in can complete; the trigger bodies
-- themselves are the live definitions.
create or replace function public.current_user_role() returns text language sql stable as $$ select 'owner' $$;
create or replace function public.is_owner() returns boolean language sql stable as $$ select true $$;
create or replace function public.is_staff() returns boolean language sql stable as $$ select true $$;
create or replace function public.has_coach_permission(uuid, text) returns boolean language sql stable as $$ select true $$;
create or replace function public.session_fee_today() returns date language sql stable as $$ select timezone('America/Los_Angeles', now())::date $$;
create or replace function public.client_frozen_until(uuid, date) returns date language sql stable as $$ select null::date $$;
create or replace function public.coach_unavailability_covers(uuid, date, int, int) returns boolean language sql stable as $$ select false $$;
create or replace function public.unpaid_balance_rule(integer, boolean, uuid, uuid, text, text)
returns table(allowed boolean, code text, message text) language sql stable as $$ select true, null::text, null::text $$;
create or replace function public.client_plan_allowance(uuid, text) returns integer language sql stable as $$ select 100 $$;
create or replace function public.sessions_toward_booking_limit(uuid, text, uuid) returns integer language sql stable as $$ select 0 $$;
create or replace function public.waiver_hash_accepted(text, text, text) returns boolean language sql stable as $$ select true $$;
create or replace function public.waive_pending_attendance_fee(uuid) returns boolean language sql as $$ select false $$;
create or replace function public.upsert_attendance_fee_decision(uuid, uuid, uuid, text, integer, text, text, boolean, timestamptz, timestamptz, text, uuid) returns void language sql as $$ select $$;
create or replace function public.coach_fee_note_text(uuid, text, integer, text, text, text) returns text language sql as $$ select '' $$;
create or replace function public.write_coach_fee_note(uuid, uuid, uuid, text, text) returns void language sql as $$ select $$;
create or replace function public.attendance_fee_quote(uuid, text, timestamptz) returns jsonb language sql as $$ select '{"cents":0,"kind":"none"}'::jsonb $$;
create or replace function public.record_attendance_charge(uuid, uuid, uuid, integer, text) returns uuid language sql as $$ select null::uuid $$;
create or replace function public.activity_subject(uuid) returns text language sql stable as $$ select 'Client' $$;
create or replace function public.log_activity(text, text, text, text, text, jsonb) returns void language plpgsql as $$
begin
  insert into public.activity_log(action, entity, entity_id, subject, summary, details)
  values ($1, $2, $3, $4, $5, $6);
end;
$$;

\i supabase/tests/live_clients_bookings_functions.sql

-- Every live trigger on clients and bookings, same events as production.
create trigger attendance_fee_record after insert or update of attendance_status on public.bookings for each row execute function public.attendance_fee_record();
create trigger attendance_fee_stamp before insert or update of attendance_status on public.bookings for each row execute function public.attendance_fee_stamp();
create trigger block_client_past_day_change before insert or delete or update on public.bookings for each row execute function public.block_client_past_day_change();
create trigger block_frozen_client_booking before insert or update of date, client_id, cancelled_at on public.bookings for each row execute function public.block_frozen_client_booking();
create trigger block_restricted_client_booking before insert on public.bookings for each row execute function public.block_restricted_client_booking();
create trigger block_unavailable_coach_booking before insert or update of trainer_id, date, slot_min, duration_min, cancelled_at on public.bookings for each row execute function public.block_unavailable_coach_booking();
create trigger reject_coach_late_cancel_window before insert or delete or update on public.bookings for each row execute function public.reject_coach_late_cancel_window();
create trigger trg_00_lock_booking_slot before insert or update of date, slot_min, trainer_id, session_type, discipline, cancelled_at, client_id on public.bookings for each row execute function public.lock_booking_slot();
create trigger trg_activity_booking_ins after insert on public.bookings for each row execute function public.trg_log_booking();
create trigger trg_activity_booking_upd after update on public.bookings for each row execute function public.trg_log_booking();
create trigger trg_block_booking_with_balance before insert on public.bookings for each row execute function public.block_booking_with_balance();
create trigger trg_block_unpaid_balance_booking before insert on public.bookings for each row execute function public.block_unpaid_balance_booking();
create trigger trg_bookings_set_updated_at before update on public.bookings for each row execute function public.bookings_set_updated_at();
create trigger trg_close_text_booking_on_staff_booking after insert on public.bookings for each row execute function public.close_text_booking_on_staff_booking();
create trigger trg_enforce_booking_limits before insert or update of date, slot_min, trainer_id, session_type, discipline, cancelled_at, client_id on public.bookings for each row execute function public.enforce_booking_limits();
create trigger trg_enforce_client_session_allowance before insert or update of attendance_status, plan_id, cancelled_at, date on public.bookings for each row execute function public.enforce_client_session_allowance();
create trigger trg_enforce_physical_assessment_booking before insert or update of date, slot_min, trainer_id, client_id, cancelled_at, is_physical_assessment, attendance_status on public.bookings for each row execute function public.enforce_physical_assessment_booking();
create trigger trg_enforce_waiver_before_booking before insert on public.bookings for each row execute function public.enforce_waiver_before_booking();
create trigger trg_link_single_session_credit before insert on public.bookings for each row execute function public.link_single_session_credit();
create trigger trg_mark_grace_booking after insert on public.bookings for each row execute function public.mark_grace_booking();
create trigger trg_prevent_checkin_with_balance before update on public.bookings for each row execute function public.prevent_checkin_with_balance();
create trigger trg_reject_lapsed_cash_membership before insert on public.bookings for each row execute function public.reject_lapsed_cash_membership();
create trigger trg_release_single_session_credit after delete on public.bookings for each row execute function public.release_single_session_credit();
create trigger trg_sync_single_session_credit_attendance after update of attendance_status on public.bookings for each row execute function public.sync_single_session_credit_attendance();
create trigger clients_guard_billing before update on public.clients for each row execute function public.clients_guard_billing();
create trigger dismiss_settled_balance_notices after update of balance_cents on public.clients for each row execute function public.dismiss_settled_balance_notices();
create trigger guard_coach_gated_client_fields before update on public.clients for each row execute function public.guard_coach_gated_client_fields();
create trigger gym_membership_cancel_notice after update of membership_cancels_at, membership_plan_id on public.clients for each row execute function public.gym_membership_cancel_notice();
create trigger preserve_membership_billing_period_on_plans_update before update of plans on public.clients for each row execute function public.preserve_membership_billing_period_on_plans_update();
create trigger preserve_package_expiry_keys_on_plans_update before update of plans on public.clients for each row execute function public.preserve_package_expiry_keys_on_plans_update();
create trigger trg_activity_client_access after update on public.clients for each row execute function public.trg_log_client_access();
create trigger trg_clients_fill_balance_ledger_gap after update of balance_cents on public.clients for each row execute function public.clients_fill_balance_ledger_gap();
create trigger trg_clients_guard_sms_invite before insert or update on public.clients for each row execute function public.clients_guard_sms_invite();
create trigger trg_clients_record_sms_decline before update of sms_opt_in on public.clients for each row execute function public.clients_record_sms_decline();
create trigger trg_guard_client_balance before update on public.clients for each row execute function public.guard_client_balance();
create trigger trg_guard_coach_plan_edits before update on public.clients for each row execute function public.guard_coach_plan_edits();
create trigger trg_preserve_session_override before update of membership_plan_id on public.clients for each row execute function public.preserve_session_override_on_plan_change();
create trigger trg_prevent_membership_self_grant before update on public.clients for each row execute function public.prevent_membership_self_grant();
create trigger trg_prevent_owner_only_client_field_edit before update on public.clients for each row execute function public.prevent_owner_only_client_field_edit();
create trigger trg_reset_grace_when_balance_clear before update of balance_cents on public.clients for each row when ((coalesce(new.balance_cents, 0) >= 0)) execute function public.reset_grace_when_balance_clear();
create trigger trg_sync_one_fitness_badge_ins after insert on public.clients for each row when ((new.membership_plan_id is not null)) execute function public.sync_one_fitness_badge();
create trigger trg_sync_one_fitness_badge_upd after update of membership_plan_id on public.clients for each row when ((old.membership_plan_id is distinct from new.membership_plan_id)) execute function public.sync_one_fitness_badge();

create or replace function public.membership_stamp_applies(p_stamp text, p_period_key text, p_today date, p_period_start date)
returns boolean language sql immutable as $$
  select case
    when p_stamp is null or p_stamp = '' then false
    when p_stamp = p_period_key then true
    when p_stamp ~ '^\d{4}-\d{2}$' and (
      p_period_key = p_stamp or p_period_key like p_stamp || '-%' or to_char(p_period_start, 'YYYY-MM') = p_stamp
    ) then true
    else false
  end;
$$;
create or replace function public.membership_override_applies(p_stamp text, p_period_key text, p_today date, p_period_start date)
returns boolean language sql immutable as $$
  select case when p_stamp is null or p_stamp = '' then true when p_stamp = p_period_key then true
    else public.membership_stamp_applies(p_stamp, p_period_key, p_today, p_period_start) end;
$$;
create or replace function public.membership_date_in_window(p_date date, p_start date, p_end date, p_open boolean)
returns boolean language sql immutable as $$
  select p_date is not null and p_start is not null and p_date >= p_start and (p_open or p_end is null or p_date < p_end);
$$;
create or replace function public.membership_billing_window(
  p_enrollment jsonb, p_anchor integer, p_today date, p_unpaid boolean default false,
  out period_start date, out period_end date, out open_ended boolean, out period_key text
) language plpgsql stable as $$
declare stored_start text; stored_end text;
begin
  stored_start := nullif(p_enrollment->>'billingPeriodStart', '');
  stored_end := nullif(p_enrollment->>'billingPeriodEnd', '');
  if stored_start ~ '^\d{4}-\d{2}-\d{2}$' and stored_end ~ '^\d{4}-\d{2}-\d{2}$' then
    period_start := stored_start::date; period_end := stored_end::date;
    open_ended := p_today >= period_end; period_key := stored_start; return;
  end if;
  period_start := date_trunc('month', p_today)::date;
  period_end := (period_start + interval '1 month')::date;
  open_ended := false; period_key := to_char(period_start, 'YYYY-MM-DD');
end; $$;
create or replace function public.enrollment_session_allowance(
  p_plan jsonb, p_enrollment jsonb, p_month text, p_legacy integer, p_legacy_month text, p_legacy_applies boolean
) returns integer language plpgsql stable as $$
declare kind text; base integer; limited boolean; override integer;
begin
  kind := coalesce(p_plan->>'kind', '');
  if kind in ('program', 'nutritionProgram') then return null; end if;
  base := coalesce((p_plan->>'maxSessions')::int, 0);
  limited := base > 0;
  if p_enrollment is not null and nullif(p_enrollment->>'maxSessionsOverride', '') is not null then
    base := greatest((p_enrollment->>'maxSessionsOverride')::int, 0); limited := true;
  end if;
  if not limited then return null; end if;
  return greatest(base, 0);
end; $$;

\i supabase/migrations/20261230194500_primary_follows_sessions.sql
update public.session_feature_flags set primary_switch_enabled = true;

insert into public.platform_settings(id, data) values ('global', '{"semiPrivateCap":4}'::jsonb);
insert into public.membership_plans(id, data) values
  ('pack20', '{"kind":"package","maxSessions":20}'),
  ('pack36', '{"kind":"package","maxSessions":36}'),
  ('pack8', '{"kind":"package","maxSessions":8}'),
  ('mem8', '{"kind":"membership","maxSessions":8}'),
  ('program', '{"kind":"program","maxSessions":0}');

create or replace function public.expect(ok boolean, label text) returns void language plpgsql as $$
begin
  if not ok then raise exception 'FAILED: %', label; end if;
  raise notice 'ok %', label;
end; $$;

create or replace function public.primary_of(cid uuid) returns text language sql as $$
  select coalesce(e->>'entryId', e->>'planId')
  from public.clients c, jsonb_array_elements(c.plans) e
  where c.profile_id = cid and coalesce((e->>'primary')::boolean, false)
  limit 1;
$$;

-- Side-effect counters start empty.
select public.expect((select count(*) from public.gym_membership_pending) = 0, 'setup has no gym notes');
select public.expect((select count(*) from pg_trigger t join pg_class c on c.oid=t.tgrelid where c.relname in ('clients','bookings') and not t.tgisinternal) >= 42, 'every live clients and bookings trigger is installed');

-- Grants under production default privileges.
select public.expect(not has_function_privilege('anon', 'public.sync_primary_membership(uuid)', 'execute'), 'anon cannot execute the switch');
select public.expect(not has_function_privilege('authenticated', 'public.sync_primary_membership(uuid)', 'execute'), 'authenticated cannot execute the switch');
select public.expect(not has_table_privilege('anon', 'public.primary_switch_errors', 'select'), 'anon cannot read switch errors');
select public.expect(not has_table_privilege('authenticated', 'public.primary_switch_errors', 'insert'), 'authenticated cannot write switch errors');

insert into public.profiles(id, role, name) values
  ('00000000-0000-0000-0000-000000000101', 'client', 'A'),
  ('00000000-0000-0000-0000-000000000102', 'client', 'B'),
  ('00000000-0000-0000-0000-000000000103', 'client', 'C'),
  ('00000000-0000-0000-0000-000000000104', 'client', 'D'),
  ('00000000-0000-0000-0000-000000000105', 'client', 'E');
insert into public.clients(profile_id, plans, membership_plan_id)
select id, '[]'::jsonb, null from public.profiles;

-- Purchase path.
update public.clients set membership_plan_id = 'pack20', plans = '[
  {"planId":"pack20","status":"active","startDate":"2026-11-08","primary":true,"maxSessionsOverride":0},
  {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"new36","maxSessionsOverride":36,"paymentIntentId":"pi_1"}
]'::jsonb where profile_id = '00000000-0000-0000-0000-000000000101';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000101') = 'new36', 'purchase switches a legacy empty primary');
select public.expect((select membership_plan_id from public.clients where profile_id='00000000-0000-0000-0000-000000000101') = 'pack36', 'purchase keeps the slot with the new primary');
select public.expect((select count(*) from public.gym_membership_pending) = 0, 'purchase switch queues no gym note');
select public.expect((select count(*) from public.charges) = 0, 'purchase switch writes no charge');
select public.expect((select count(*) from public.client_notices) = 0, 'purchase switch writes no client notice');
select public.expect((select count(*) from public.attendance_emails) = 0, 'purchase switch sends no email row');
select public.expect((select e->>'maxSessionsOverride' from public.clients c, jsonb_array_elements(c.plans) e where c.profile_id='00000000-0000-0000-0000-000000000101' and e->>'entryId'='new36') = '36', 'purchase switch leaves the session count');

-- Booked but not checked in: last session still counts, primary stays.
update public.clients set membership_plan_id='pack8', plans='[
  {"planId":"pack8","status":"active","startDate":"2026-12-01","entryId":"b8","primary":true,"maxSessionsOverride":1},
  {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"b36","maxSessionsOverride":36}
]'::jsonb where profile_id='00000000-0000-0000-0000-000000000102';
insert into public.bookings(id, client_id, trainer_id, date, slot_min, session_type, plan_id, attendance_status)
values ('20000000-0000-0000-0000-000000000102', '00000000-0000-0000-0000-000000000102', '00000000-0000-0000-0000-000000000199', timezone('America/Los_Angeles', now())::date + 1, 600, 'one-on-one', 'pack8', null);
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000102') = 'b8', 'a booked unused last session does not move primary');

-- Check-in uses that session, then primary moves, and the booking stays on the old entry.
update public.bookings set attendance_status='checked-in' where id='20000000-0000-0000-0000-000000000102';
select public.expect((select attendance_status from public.bookings where id='20000000-0000-0000-0000-000000000102') = 'checked-in', 'check-in is kept');
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000102') = 'b36', 'check-in of the last session switches primary');
select public.expect(
  (select e->'bookedIds' from public.clients c, jsonb_array_elements(c.plans) e where c.profile_id='00000000-0000-0000-0000-000000000102' and e->>'entryId'='b36') is null,
  'the switch does not write booking ids onto the new primary'
);

-- A client check-in must still move primary. The self-grant guard would
-- otherwise put the old plans back.
update public.membership_plans set data = data || '{"priceCents":100}'::jsonb where id in ('pack8','pack36');
create or replace function public.current_user_role() returns text language sql stable as $$
  select coalesce(nullif(current_setting('test.role', true), ''), 'owner')
$$;
update public.clients set membership_plan_id='pack8', plans='[
  {"planId":"pack8","status":"active","startDate":"2026-12-01","entryId":"c8","primary":true,"maxSessionsOverride":1},
  {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"c36","maxSessionsOverride":36}
]'::jsonb where profile_id='00000000-0000-0000-0000-000000000102';
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('test.role', 'client', false);
insert into public.bookings(id, client_id, trainer_id, date, slot_min, session_type, plan_id)
values ('20000000-0000-0000-0000-000000000112', '00000000-0000-0000-0000-000000000102', '00000000-0000-0000-0000-000000000197', timezone('America/Los_Angeles', now())::date, 800, 'one-on-one', 'pack8');
update public.bookings set attendance_status='checked-in' where id='20000000-0000-0000-0000-000000000112';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000102') = 'c36', 'a client check-in still moves primary');
select set_config('request.jwt.claim.role', 'service_role', false);
select set_config('test.role', 'owner', false);

-- Program in the slot is not displaced.
update public.clients set membership_plan_id='program', plans='[
  {"planId":"program","status":"active","startDate":"2026-12-01","entryId":"prog","primary":true},
  {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"p36","maxSessionsOverride":36}
]'::jsonb where profile_id='00000000-0000-0000-0000-000000000103';
select public.expect((select membership_plan_id from public.clients where profile_id='00000000-0000-0000-0000-000000000103') = 'program', 'a program slot is not displaced');

-- Switch failure must not roll back a check-in.
create or replace function public.sync_primary_membership(p_client uuid) returns boolean language plpgsql as $$
begin
  raise exception 'forced switch failure';
end; $$;
update public.clients set membership_plan_id='pack8', plans='[
  {"planId":"pack8","status":"active","startDate":"2026-12-01","entryId":"f8","primary":true,"maxSessionsOverride":1},
  {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"f36","maxSessionsOverride":36}
]'::jsonb where profile_id='00000000-0000-0000-0000-000000000104';
insert into public.bookings(id, client_id, trainer_id, date, slot_min, session_type, plan_id)
values ('20000000-0000-0000-0000-000000000104', '00000000-0000-0000-0000-000000000104', '00000000-0000-0000-0000-000000000198', timezone('America/Los_Angeles', now())::date, 700, 'one-on-one', 'pack8');
update public.bookings set attendance_status='checked-in' where id='20000000-0000-0000-0000-000000000104';
select public.expect((select attendance_status from public.bookings where id='20000000-0000-0000-0000-000000000104') = 'checked-in', 'a failed switch does not roll back the check-in');
select public.expect(exists(select 1 from public.primary_switch_errors where client_id='00000000-0000-0000-0000-000000000104'), 'a failed switch is logged');

-- Restore the real switch and confirm a later write still works, without recursion blowing up.
create or replace function public.membership_stamp_applies(p_stamp text, p_period_key text, p_today date, p_period_start date)
returns boolean language sql immutable as $$
  select case
    when p_stamp is null or p_stamp = '' then false
    when p_stamp = p_period_key then true
    when p_stamp ~ '^\d{4}-\d{2}$' and (
      p_period_key = p_stamp or p_period_key like p_stamp || '-%' or to_char(p_period_start, 'YYYY-MM') = p_stamp
    ) then true
    else false
  end;
$$;
create or replace function public.membership_override_applies(p_stamp text, p_period_key text, p_today date, p_period_start date)
returns boolean language sql immutable as $$
  select case when p_stamp is null or p_stamp = '' then true when p_stamp = p_period_key then true
    else public.membership_stamp_applies(p_stamp, p_period_key, p_today, p_period_start) end;
$$;
create or replace function public.membership_date_in_window(p_date date, p_start date, p_end date, p_open boolean)
returns boolean language sql immutable as $$
  select p_date is not null and p_start is not null and p_date >= p_start and (p_open or p_end is null or p_date < p_end);
$$;
create or replace function public.membership_billing_window(
  p_enrollment jsonb, p_anchor integer, p_today date, p_unpaid boolean default false,
  out period_start date, out period_end date, out open_ended boolean, out period_key text
) language plpgsql stable as $$
declare stored_start text; stored_end text;
begin
  stored_start := nullif(p_enrollment->>'billingPeriodStart', '');
  stored_end := nullif(p_enrollment->>'billingPeriodEnd', '');
  if stored_start ~ '^\d{4}-\d{2}-\d{2}$' and stored_end ~ '^\d{4}-\d{2}-\d{2}$' then
    period_start := stored_start::date; period_end := stored_end::date;
    open_ended := p_today >= period_end; period_key := stored_start; return;
  end if;
  period_start := date_trunc('month', p_today)::date;
  period_end := (period_start + interval '1 month')::date;
  open_ended := false; period_key := to_char(period_start, 'YYYY-MM-DD');
end; $$;
create or replace function public.enrollment_session_allowance(
  p_plan jsonb, p_enrollment jsonb, p_month text, p_legacy integer, p_legacy_month text, p_legacy_applies boolean
) returns integer language plpgsql stable as $$
declare kind text; base integer; limited boolean; override integer;
begin
  kind := coalesce(p_plan->>'kind', '');
  if kind in ('program', 'nutritionProgram') then return null; end if;
  base := coalesce((p_plan->>'maxSessions')::int, 0);
  limited := base > 0;
  if p_enrollment is not null and nullif(p_enrollment->>'maxSessionsOverride', '') is not null then
    base := greatest((p_enrollment->>'maxSessionsOverride')::int, 0); limited := true;
  end if;
  if not limited then return null; end if;
  return greatest(base, 0);
end; $$;

\i supabase/migrations/20261230194500_primary_follows_sessions.sql
update public.session_feature_flags set primary_switch_enabled = true;
update public.clients set plans = plans where profile_id='00000000-0000-0000-0000-000000000104';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000104') = 'f36', 'switch recovers after the forced failure');
select public.expect((select count(*) from public.primary_switch_errors) < 20, 'the switch does not recurse');

-- Membership to package must not queue an EnrichFit cancel note while the membership is still held.
update public.clients set membership_plan_id='mem8', plans='[
  {"planId":"mem8","status":"active","startDate":"2026-11-01","entryId":"m8","primary":true,"maxSessionsOverride":0,"billingPeriodStart":"2026-12-01","billingPeriodEnd":"2027-01-01"},
  {"planId":"pack36","status":"active","startDate":"2026-12-30","entryId":"m36","maxSessionsOverride":36}
]'::jsonb where profile_id='00000000-0000-0000-0000-000000000105';
select public.expect(public.primary_of('00000000-0000-0000-0000-000000000105') = 'm36', 'empty membership yields to the package');
select public.expect(not exists(select 1 from public.gym_membership_pending where client_id='00000000-0000-0000-0000-000000000105'), 'slot move does not queue an EnrichFit cancel note');

-- Rollback removes the switch and restores the previous cancel-note rule.
\i supabase/manual/rollback_primary_follows_sessions.sql
select public.expect(to_regprocedure('public.sync_primary_membership(uuid)') is null, 'rollback drops the switch');
select public.expect(not exists(select 1 from pg_trigger where tgname='trg_sync_primary_on_booking'), 'rollback drops the booking trigger');

select 'faithful primary-session checks passed' as result;
