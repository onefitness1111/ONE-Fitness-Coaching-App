CREATE OR REPLACE FUNCTION public.attendance_fee_record()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  quote jsonb;
  cents integer := 0;
  kind text := 'none';
  reason text;
  returns_session boolean := true;
  marked timestamptz := coalesce(new.attendance_marked_at, now());
  waived timestamptz;
  waive_reason text;
  charge_id uuid;
  outcome text;
  did_waive boolean := false;
  note text;
begin
  if tg_op = 'UPDATE' and new.attendance_status is not distinct from old.attendance_status then
    return null;
  end if;
  if new.attendance_status is null and tg_op = 'INSERT' then
    return null;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('session_fee:' || new.id::text, 0));

  if new.attendance_status is null
     or new.attendance_status in ('checked-in', 'attended') then
    did_waive := public.waive_pending_attendance_fee(new.id);
    if did_waive then
      waived := now();
      waive_reason := coalesce(new.attendance_status, 'cleared');
      perform public.upsert_attendance_fee_decision(
        new.id, new.client_id, new.trainer_id, new.attendance_status,
        0, 'none', 'waived', true, marked, waived, waive_reason, null
      );
      note := public.coach_fee_note_text(new.client_id, new.attendance_status, 0, 'none', 'waived', 'waived');
      perform public.write_coach_fee_note(new.id, new.client_id, new.trainer_id, 'waived', note);
    end if;
    return null;
  end if;

  if new.attendance_status = 'early-cancel' then
    did_waive := public.waive_pending_attendance_fee(new.id);
    perform public.upsert_attendance_fee_decision(
      new.id, new.client_id, new.trainer_id, 'early-cancel',
      0, 'free', null, true, marked,
      case when did_waive then now() else null end,
      case when did_waive then 'early-cancel' else null end,
      null
    );
    note := public.coach_fee_note_text(new.client_id, 'early-cancel', 0, 'free', null, 'waived');
    perform public.write_coach_fee_note(new.id, new.client_id, new.trainer_id, 'waived', note);
    return null;
  end if;

  if new.attendance_status not in ('late-cancel', 'no-show') then
    perform public.waive_pending_attendance_fee(new.id);
    return null;
  end if;

  quote := public.attendance_fee_quote(new.id, new.attendance_status, marked);
  cents := coalesce((quote ->> 'cents')::integer, 0);
  kind := coalesce(quote ->> 'kind', 'none');
  reason := quote ->> 'reason';
  returns_session := coalesce((quote ->> 'returnsSession')::boolean, new.attendance_status <> 'no-show');

  if cents > 0 then
    charge_id := public.record_attendance_charge(
      new.id, new.client_id, new.trainer_id, cents, kind
    );
    if charge_id is null then
      cents := 0;
      kind := 'skipped';
      reason := 'already-charged';
      outcome := 'skipped';
    else
      outcome := 'added';
    end if;
  else
    perform public.waive_pending_attendance_fee(new.id);
    outcome := 'skipped';
  end if;

  perform public.upsert_attendance_fee_decision(
    new.id, new.client_id, new.trainer_id, new.attendance_status,
    cents, kind, reason, returns_session, marked, null, null, charge_id
  );
  note := public.coach_fee_note_text(new.client_id, new.attendance_status, cents, kind, reason, outcome);
  perform public.write_coach_fee_note(new.id, new.client_id, new.trainer_id, outcome, note);
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_fee_stamp()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if tg_op = 'INSERT' then
    if new.attendance_status is not null then
      new.attendance_marked_at := coalesce(new.attendance_marked_at, now());
    end if;
  elsif new.attendance_status is distinct from old.attendance_status then
    new.attendance_marked_at := now();
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.block_booking_with_balance()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is not null
     and auth.uid() = new.client_id
     and public.current_user_role() = 'client'
     and exists (
       select 1 from public.clients
        where profile_id = new.client_id
          and (balance_cents < 0 or has_outstanding_balance = true)
     ) then
    raise exception 'BALANCE_DUE: You have an unpaid balance. Please pay it before booking another session.';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.block_client_past_day_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  today date := public.session_fee_today();
begin
  if auth.uid() is null or auth.role() = 'service_role' then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if public.current_user_role() in ('owner', 'coach') then
    return case when tg_op = 'DELETE' then old else new end;
  end if;

  if tg_op in ('UPDATE', 'DELETE') then
    if old.date < today then
      raise exception using
        message = 'Only a coach or the owner can change a session from an earlier day.',
        hint = 'past-day-locked';
    end if;
    if old.attendance_status in ('late-cancel', 'early-cancel', 'no-show') then
      raise exception using
        message = 'Your coach already marked this session. Message ONE Fitness to change it.',
        hint = 'attendance-locked';
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;

  if new.date < today then
    raise exception using
      message = 'Only a coach or the owner can change a session from an earlier day.',
      hint = 'past-day-locked';
  end if;

  if (tg_op = 'INSERT' and new.attendance_status is not null and new.attendance_status <> 'checked-in')
     or (tg_op = 'UPDATE' and new.attendance_status is distinct from old.attendance_status
         and (new.attendance_status is distinct from 'checked-in' or old.attendance_status is not null)) then
    raise exception using
      message = 'Only a coach or the owner can mark attendance.',
      hint = 'attendance-locked';
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.block_frozen_client_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  until_day date;
  when_text text;
begin
  if new.cancelled_at is not null then
    return new;
  end if;
  if tg_op = 'UPDATE'
     and new.date is not distinct from old.date
     and new.client_id is not distinct from old.client_id
     and old.cancelled_at is null then
    return new;
  end if;
  -- The owner is the only one who can still book a frozen day.
  if auth.role() is distinct from 'service_role'
     and public.current_user_role() = 'owner' then
    return new;
  end if;

  until_day := public.client_frozen_until(new.client_id, new.date);
  if until_day is null then
    return new;
  end if;

  if until_day = 'infinity'::date then
    if auth.uid() = new.client_id then
      raise exception using
        message = 'Your account is frozen. Message ONE Fitness to resume it.',
        hint = 'membership-frozen';
    end if;
    raise exception using
      message = 'This client''s account is frozen, so they can''t be booked.',
      hint = 'membership-frozen';
  end if;

  when_text := to_char(until_day, 'FMMon FMDD');
  if auth.uid() = new.client_id then
    raise exception using
      message = format('Your account is frozen until %s. You can book sessions starting that day.', when_text),
      hint = 'membership-frozen';
  end if;
  raise exception using
    message = format('This client''s account is frozen until %s. They can be booked starting that day.', when_text),
    hint = 'membership-frozen';
end;
$function$;

CREATE OR REPLACE FUNCTION public.block_restricted_client_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.role() = 'service_role' or public.current_user_role() = 'owner' then
    return new;
  end if;
  if exists (
    select 1 from public.clients
    where profile_id = new.client_id
      and booking_restricted
  ) then
    raise exception 'This client is restricted from booking until the owner lifts it.';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.block_unavailable_coach_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.cancelled_at is not null then
    return new;
  end if;
  if tg_op = 'UPDATE'
     and new.trainer_id is not distinct from old.trainer_id
     and new.date is not distinct from old.date
     and new.slot_min is not distinct from old.slot_min
     and new.duration_min is not distinct from old.duration_min
     and old.cancelled_at is null then
    return new;
  end if;

  if public.coach_unavailability_covers(
       new.trainer_id,
       new.date,
       new.slot_min,
       new.duration_min
     ) then
    raise exception using
      message = 'This coach is unavailable at that time.',
      hint = 'coach_unavailable';
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.block_unpaid_balance_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  owed integer := 0;
  used boolean := false;
  r record;
  target text;
begin
  -- Pure service_role calls (book_single_session / webhooks) already enforce
  -- the shared rule explicitly so paid single sessions can settle the balance.
  if auth.role() = 'service_role' and auth.uid() is null then
    return new;
  end if;

  select coalesce(c.balance_cents, 0), coalesce(c.grace_booking_used, false)
    into owed, used
  from public.clients c
  where c.profile_id = new.client_id
  for update;

  if not found then
    owed := 0;
    used := false;
  end if;

  target := case when tg_table_name = 'waitlist' then 'waitlist' else 'booking' end;

  select * into r
  from public.unpaid_balance_rule(owed, used, new.client_id, auth.uid(), public.current_user_role(), target);

  if not r.allowed then
    raise exception '%: %', r.code, r.message;
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.bookings_set_updated_at()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  new.updated_at := now();
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.clients_fill_balance_ledger_gap()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  ledger_sum integer;
  gap integer;
begin
  if new.balance_cents is not distinct from old.balance_cents then
    return new;
  end if;
  select coalesce(sum(delta_cents), 0) into ledger_sum
  from public.client_balance_ledger
  where client_id = new.profile_id;
  gap := coalesce(new.balance_cents, 0) - ledger_sum;
  if gap = 0 then
    return new;
  end if;
  insert into public.client_balance_ledger (
    client_id, fee_type, amount_cents, delta_cents, created_by,
    status, related_at, description
  ) values (
    new.profile_id,
    case when gap > 0 then 'credit' else 'adjustment' end,
    gap,
    gap,
    auth.uid(),
    'posted',
    now(),
    'Balance change'
  );
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.clients_guard_billing()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  caller uuid := auth.uid();
  allowed boolean := auth.role() = 'service_role'
    or public.current_user_role() = 'owner'
    or caller = old.profile_id;
  coach_first_address boolean := public.current_user_role() = 'coach'
    and (
      old.billing_address is null
      or coalesce(btrim(old.billing_address->>'line1'), '') = ''
    );
begin
  if current_setting('app.allow_grace', true) = '1' then
    new.stripe_customer_id := old.stripe_customer_id;
    new.stripe_subscription_id := old.stripe_subscription_id;
    new.stripe_schedule_id := old.stripe_schedule_id;
    new.pending_plan_price_id := old.pending_plan_price_id;
    new.billing_address := old.billing_address;
    new.billing_anchor_day := old.billing_anchor_day;
    new.balance_cents := old.balance_cents;
    new.has_outstanding_balance := old.has_outstanding_balance;
    new.outstanding_balance_cents := old.outstanding_balance_cents;
    new.outstanding_invoice_id := old.outstanding_invoice_id;
    new.outstanding_invoice_url := old.outstanding_invoice_url;
    new.outstanding_since := old.outstanding_since;
    return new;
  end if;
  if allowed then
    return new;
  end if;
  new.stripe_customer_id := old.stripe_customer_id;
  new.stripe_subscription_id := old.stripe_subscription_id;
  new.stripe_schedule_id := old.stripe_schedule_id;
  new.pending_plan_price_id := old.pending_plan_price_id;
  new.billing_anchor_day := old.billing_anchor_day;
  new.balance_cents := old.balance_cents;
  new.has_outstanding_balance := old.has_outstanding_balance;
  new.outstanding_balance_cents := old.outstanding_balance_cents;
  new.outstanding_invoice_id := old.outstanding_invoice_id;
  new.outstanding_invoice_url := old.outstanding_invoice_url;
  new.outstanding_since := old.outstanding_since;
  new.grace_booking_used := old.grace_booking_used;
  if not coach_first_address then
    new.billing_address := old.billing_address;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.clients_guard_sms_invite()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if coalesce(auth.role(), '') = 'service_role' then
    return new;
  end if;

  if tg_op = 'UPDATE' then
    new.sms_invite_sent_at := old.sms_invite_sent_at;
    new.sms_invite_text := old.sms_invite_text;
  else
    new.sms_invite_sent_at := null;
    new.sms_invite_text := null;
  end if;

  -- The profiles opt-out trigger sets this for its one clients update.
  -- It does not let the app invent or clear an invite.
  if current_setting('app.sms_decline_stamp', true) is distinct from 'on' then
    if tg_op = 'INSERT' then
      if auth.uid() is distinct from new.profile_id then
        new.sms_declined_at := null;
      end if;
    elsif new.sms_declined_at is distinct from old.sms_declined_at
      and auth.uid() is distinct from new.profile_id then
      new.sms_declined_at := old.sms_declined_at;
    end if;
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.clients_record_sms_decline()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if tg_op = 'UPDATE'
     and old.sms_opt_in is true
     and new.sms_opt_in is distinct from true
     and new.sms_declined_at is null then
    new.sms_declined_at := now();
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.close_text_booking_on_staff_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  actor text;
begin
  if new.client_id is null or new.cancelled_at is not null then
    return new;
  end if;
  select p.role into actor
  from public.profiles p
  where p.id = auth.uid()
    and p.deleted_at is null;
  if actor is distinct from 'coach' and actor is distinct from 'owner' then
    return new;
  end if;
  update public.text_booking_offers
     set status = 'superseded',
         resolved_at = now(),
         outcome = 'coach_booked'
   where client_id = new.client_id
     and status = 'open';
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.dismiss_settled_balance_notices()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if coalesce(new.balance_cents, 0) >= 0
     and coalesce(old.balance_cents, 0) < 0 then
    update public.client_notices
       set dismissed_at = now()
     where client_id = new.profile_id
       and kind = 'balance_due'
       and title = 'Outstanding balance'
       and dismissed_at is null;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_booking_limits()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  session_len constant integer := 60;
  large_group_cap constant integer := 15;
  cap integer;
  used_count integer;
  conflict_exists boolean;
  client_conflict boolean;
  semi_private_cap integer;
  settings jsonb;
  own_cap integer;
begin
  perform pg_advisory_xact_lock(hashtextextended(new.trainer_id::text || new.date::text, 0));
  if new.client_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('client:' || new.client_id::text || ':' || new.date::text, 0));
  end if;

  if new.cancelled_at is not null then
    return new;
  end if;

  if new.overridden_by is not null then
    if auth.role() is distinct from 'service_role'
       and not coalesce(public.is_owner(), false) then
      raise exception 'Only the owner can override a booking capacity or scheduling conflict.';
    end if;
    return new;
  end if;

  select exists (
    select 1 from public.bookings b
    where b.trainer_id = new.trainer_id
      and b.date = new.date
      and b.cancelled_at is null
      and b.id <> new.id
      and abs(b.slot_min - new.slot_min) < session_len
      and (
        b.slot_min <> new.slot_min
        or b.session_type is distinct from new.session_type
        or b.discipline is distinct from new.discipline
      )
  ) into conflict_exists;
  if conflict_exists then
    raise exception 'This coach already has a session that overlaps this time slot.';
  end if;

  select exists (
    select 1 from public.bookings b
    where b.client_id = new.client_id
      and b.date = new.date
      and b.cancelled_at is null
      and b.id <> new.id
      and abs(b.slot_min - new.slot_min) < session_len
  ) into client_conflict;
  if client_conflict then
    raise exception 'This client already has a session that overlaps this time.';
  end if;

  select data -> 'scheduling' into settings from public.platform_settings where id = 'global';
  own_cap := nullif(settings -> 'sessionTypeCaps' ->> new.session_type, '')::integer;
  semi_private_cap := coalesce((settings ->> 'semiPrivateCap')::integer, 4);

  if new.session_type in ('one-on-one', 'assessment-call', 'assessment-in-person') then
    cap := 1;
  elsif own_cap is not null and own_cap > 0 then
    cap := own_cap;
  elsif new.session_type = 'large-group' then
    cap := large_group_cap;
  else
    cap := semi_private_cap;
  end if;

  select count(*) into used_count
    from public.bookings b
    where b.trainer_id = new.trainer_id
      and b.date = new.date
      and b.slot_min = new.slot_min
      and b.cancelled_at is null
      and b.id <> new.id;

  if used_count >= cap then
    raise exception 'This session is already at capacity (%/%).', used_count, cap;
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_client_session_allowance()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  allowance integer;
  used integer;
begin
  if new.cancelled_at is not null then
    return new;
  end if;
  if coalesce(new.is_physical_assessment, false) then
    return new;
  end if;
  if coalesce(new.attendance_status, '') in ('early-cancel', 'late-cancel') then
    return new;
  end if;
  if new.plan_id is null or new.plan_id like 'single:%' then
    return new;
  end if;
  -- Staff can still book someone past the limit, the same way the app
  -- already lets them. A client booking themselves cannot.
  if auth.role() = 'service_role' or public.current_user_role() in ('coach', 'owner') then
    return new;
  end if;
  if new.overridden_by is not null then
    return new;
  end if;

  -- One lock per client and plan, so two bookings at the same moment are
  -- counted one after the other. The second sees the first.
  perform pg_advisory_xact_lock(hashtextextended('allowance:' || new.client_id::text || ':' || new.plan_id, 0));
  perform 1 from public.clients where profile_id = new.client_id for update;

  allowance := public.client_plan_allowance(new.client_id, new.plan_id);
  if allowance is null then
    return new;
  end if;
  used := public.sessions_toward_booking_limit(new.client_id, new.plan_id, new.id);
  if used >= allowance then
    raise exception 'booking-limit: You''ve booked all % sessions on this plan. Cancelling one frees the spot right away.', allowance;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_physical_assessment_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  staff boolean;
  prior_assessment integer;
  grandfathered boolean;
begin
  if new.cancelled_at is not null then
    return new;
  end if;
  if coalesce(new.attendance_status, '') in ('early-cancel', 'late-cancel') then
    return new;
  end if;

  staff := auth.role() = 'service_role' or coalesce(public.is_staff(), false);

  if coalesce(new.is_physical_assessment, false) then
    select count(*) into prior_assessment
      from public.bookings b
     where b.client_id = new.client_id
       and b.id <> new.id
       and coalesce(b.is_physical_assessment, false)
       and b.cancelled_at is null
       and coalesce(b.attendance_status, '') not in ('early-cancel', 'late-cancel');
    if prior_assessment >= 1 and not staff then
      raise exception 'A free physical assessment can be booked only once.';
    end if;
    return new;
  end if;

  if staff then
    return new;
  end if;

  select
    exists (
      select 1 from public.bookings b
      where b.client_id = new.client_id
        and b.id <> new.id
    )
    or exists (
      select 1 from public.clients c
      where c.profile_id = new.client_id
        and (
          c.membership_plan_id is not null
          or exists (
            select 1
            from jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
            where coalesce(e->>'status', '') = 'active'
          )
        )
    )
    or exists (
      select 1 from public.client_records r
      where r.profile_id = new.client_id
        and coalesce(r.data -> 'intake' -> 'physical' ->> 'completed', '') in ('true', 't')
    )
    or exists (
      select 1 from public.bookings b
      where b.client_id = new.client_id
        and coalesce(b.is_physical_assessment, false)
        and b.cancelled_at is null
    )
  into grandfathered;

  if not grandfathered then
    raise exception 'Book the free physical assessment before a regular session.';
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_waiver_before_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  missing text;
begin
  if new.cancelled_at is not null then
    return new;
  end if;
  if auth.role() = 'service_role' or public.current_user_role() in ('coach', 'owner') then
    return new;
  end if;

  select d.data->>'title' into missing
  from public.waiver_docs d
  cross join lateral (
    select encode(extensions.digest(convert_to(coalesce(d.data->>'body', ''), 'UTF8'), 'sha256'), 'hex') as cur
  ) h
  where coalesce((d.data->>'archived')::boolean, false) = false
    and coalesce((d.data->>'required')::boolean, true) = true
    and coalesce(d.data->>'scope', 'general') = 'general'
    and not exists (
      select 1
      from public.waiver_signatures s
      where s.client_id = new.client_id
        and s.doc_id = d.id
        and public.waiver_hash_accepted(d.id, s.document_version_hash, h.cur)
    )
  limit 1;

  if missing is not null then
    raise exception 'waiver-required: Please sign "%" before booking.', missing;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.guard_client_balance()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if tg_op = 'UPDATE'
     and new.balance_cents is distinct from old.balance_cents
     and not (auth.role() = 'service_role' or public.current_user_role() = 'owner')
  then
    new.balance_cents := old.balance_cents;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.activity_subject(p_client uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if auth.role() = 'anon' then
    raise exception 'Not allowed.';
  end if;
  if auth.role() is distinct from 'service_role'
     and session_user not in ('postgres', 'supabase_admin')
     and not coalesce(public.is_staff(), false)
     and auth.uid() is distinct from p_client then
    raise exception 'Not allowed.';
  end if;
  return coalesce((select name from public.profiles where id = p_client), 'A client');
end;
$function$;

CREATE OR REPLACE FUNCTION public.current_user_role()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select p.role
  from public.profiles p
  where auth.uid() is not null
    and p.id = auth.uid()
    and p.deleted_at is null;
$function$;

CREATE OR REPLACE FUNCTION public.guard_coach_gated_client_fields()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.role() = 'service_role' or public.current_user_role() = 'owner' then
    return new;
  end if;
  new.membership_paused := old.membership_paused;
  new.membership_paused_at := old.membership_paused_at;
  new.membership_paused_days := old.membership_paused_days;
  new.membership_freeze_ends_at := old.membership_freeze_ends_at;
  new.booking_restricted := old.booking_restricted;
  new.booking_restricted_reason := old.booking_restricted_reason;
  new.booking_restricted_at := old.booking_restricted_at;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.guard_coach_plan_edits()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if current_user is distinct from 'authenticated' then
    return new;
  end if;
  if public.current_user_role() is distinct from 'coach'
     or auth.uid() is not distinct from old.profile_id then
    return new;
  end if;
  if public.has_coach_permission(auth.uid(), 'edit_plans') then
    return new;
  end if;
  if new.plans is distinct from old.plans
     or new.membership_plan_id is distinct from old.membership_plan_id
     or new.session_count_override is distinct from old.session_count_override
     or new.session_count_override_month is distinct from old.session_count_override_month
     or new.membership_cancels_at is distinct from old.membership_cancels_at then
    raise exception 'You don''t have permission to edit plans and memberships. Ask the owner.'
      using errcode = '42501';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.gym_membership_cancel_notice()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION public.gym_notice_plan_is_membership(p_plan text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1
    from public.membership_plans m
    where m.id = p_plan
      and coalesce(m.data->>'kind', '') = 'membership'
  );
$function$;

CREATE OR REPLACE FUNCTION public.gym_notice_queue_cancel(p_client uuid, p_name text, p_ends date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_client is null or p_ends is null then
    return;
  end if;
  delete from public.gym_membership_pending
   where client_id = p_client
     and kind = 'cancel';
  insert into public.gym_membership_pending (client_id, client_name, kind, ends_on)
  values (p_client, public.gym_notice_clean_name(p_name), 'cancel', p_ends);
end;
$function$;

CREATE OR REPLACE FUNCTION public.link_single_session_credit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  cid uuid;
  c   public.single_session_credits%rowtype;
begin
  if new.plan_id is null or new.plan_id not like 'single:%' then
    return new;
  end if;
  begin
    cid := substr(new.plan_id, 8)::uuid;
  exception when others then
    raise exception 'SINGLE_SESSION_INVALID: That single-session credit is not valid.';
  end;

  select * into c from public.single_session_credits where id = cid for update;
  if not found or c.client_id <> new.client_id then
    raise exception 'SINGLE_SESSION_INVALID: That single-session credit is not valid.';
  end if;
  if c.status <> 'active' then
    raise exception 'SINGLE_SESSION_INVALID: That single session was refunded.';
  end if;
  if c.booking_id is not null and c.booking_id <> new.id then
    raise exception 'SINGLE_SESSION_USED: That single session has already been used.';
  end if;
  if c.session_type <> new.session_type then
    raise exception 'SINGLE_SESSION_TYPE: That single session is for a different session type.';
  end if;
  if new.date::timestamp > (c.expires_at at time zone 'UTC') then
    raise exception 'SINGLE_SESSION_EXPIRED: That single session expires before this date.';
  end if;
  if c.expires_at < now() then
    raise exception 'SINGLE_SESSION_EXPIRED: That single session has expired.';
  end if;

  update public.single_session_credits set booking_id = new.id where id = cid;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.lock_booking_slot()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.trainer_id is not null and new.date is not null then
    perform pg_advisory_xact_lock(hashtextextended(new.trainer_id::text || new.date::text, 0));
  end if;
  if new.client_id is not null and new.date is not null then
    perform pg_advisory_xact_lock(hashtextextended('client:' || new.client_id::text || ':' || new.date::text, 0));
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.log_activity(p_action text, p_entity text, p_entity_id text, p_subject text, p_summary text, p_details jsonb DEFAULT NULL::jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_actor uuid := auth.uid();
  v_name  text;
begin
  if auth.role() = 'anon'
     or (auth.uid() is null and auth.role() is distinct from 'service_role'
         and session_user not in ('postgres', 'supabase_admin')) then
    raise exception 'Not allowed.';
  end if;

  if v_actor is not null then
    select name into v_name from public.profiles where id = v_actor;
  end if;

  insert into public.activity_log (actor_id, actor_name, action, entity, entity_id, subject, summary, details)
  values (
    v_actor,
    coalesce(v_name, case when v_actor is null then 'System' else 'Staff' end),
    p_action, p_entity, p_entity_id, p_subject, p_summary, p_details
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.mark_grace_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if public.current_user_role() is distinct from 'coach' then
    return new;
  end if;
  if auth.uid() is not distinct from new.client_id then
    return new;
  end if;
  perform set_config('app.allow_grace', '1', true);
  update public.clients
     set grace_booking_used = true
   where profile_id = new.client_id
     and coalesce(balance_cents, 0) < 0
     and grace_booking_used = false;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.preserve_membership_billing_period_on_plans_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
declare
  next jsonb := '[]'::jsonb;
  incoming jsonb;
  prior jsonb;
  merged jsonb;
  match jsonb;
begin
  if new.plans is null or jsonb_typeof(new.plans) <> 'array' then
    return new;
  end if;
  if old.plans is null or jsonb_typeof(old.plans) <> 'array' then
    return new;
  end if;

  for incoming in select value from jsonb_array_elements(new.plans)
  loop
    merged := incoming;
    match := null;
    select e into match
    from jsonb_array_elements(old.plans) e
    where e->>'planId' is not distinct from incoming->>'planId'
      and coalesce(e->>'subscriptionId', '') = coalesce(incoming->>'subscriptionId', '')
      and coalesce(e->>'entryId', '') = coalesce(incoming->>'entryId', '')
    limit 1;
    if match is null then
      select e into match
      from jsonb_array_elements(old.plans) e
      where e->>'planId' is not distinct from incoming->>'planId'
        and coalesce(e->>'subscriptionId', '') = coalesce(incoming->>'subscriptionId', '')
      limit 1;
    end if;
    if match is not null then
      if not (incoming ? 'billingPeriodStart')
         and nullif(match->>'billingPeriodStart', '') is not null then
        merged := merged || jsonb_build_object('billingPeriodStart', match->>'billingPeriodStart');
      end if;
      if not (incoming ? 'billingPeriodEnd')
         and nullif(match->>'billingPeriodEnd', '') is not null then
        merged := merged || jsonb_build_object('billingPeriodEnd', match->>'billingPeriodEnd');
      end if;
      if not (incoming ? 'billingPeriodInvoiceId')
         and nullif(match->>'billingPeriodInvoiceId', '') is not null then
        merged := merged || jsonb_build_object('billingPeriodInvoiceId', match->>'billingPeriodInvoiceId');
      end if;
    end if;
    next := next || jsonb_build_array(merged);
  end loop;

  new.plans := next;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.preserve_package_expiry_keys_on_plans_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
declare
  next jsonb := '[]'::jsonb;
  incoming jsonb;
  merged jsonb;
  match jsonb;
begin
  if new.plans is null or jsonb_typeof(new.plans) <> 'array' then
    return new;
  end if;
  if old.plans is null or jsonb_typeof(old.plans) <> 'array' then
    return new;
  end if;

  for incoming in select value from jsonb_array_elements(new.plans)
  loop
    merged := incoming;
    match := null;
    select e into match
    from jsonb_array_elements(old.plans) e
    where e->>'planId' is not distinct from incoming->>'planId'
      and coalesce(e->>'subscriptionId', '') = coalesce(incoming->>'subscriptionId', '')
      and coalesce(e->>'entryId', '') = coalesce(incoming->>'entryId', '')
      and coalesce(e->>'startDate', '') = coalesce(incoming->>'startDate', '')
    limit 1;
    if match is not null then
      if not (incoming ? 'sessionsRemainingAtExpiry')
         and nullif(match->>'sessionsRemainingAtExpiry', '') is not null then
        merged := merged || jsonb_build_object(
          'sessionsRemainingAtExpiry', (match->>'sessionsRemainingAtExpiry')::integer
        );
      end if;
      if not (incoming ? 'maxSessionsOverrideBeforeExpiry')
         and nullif(match->>'maxSessionsOverrideBeforeExpiry', '') is not null then
        merged := merged || jsonb_build_object(
          'maxSessionsOverrideBeforeExpiry', (match->>'maxSessionsOverrideBeforeExpiry')::integer
        );
      end if;
      if not (incoming ? 'expiredAt')
         and nullif(match->>'expiredAt', '') is not null then
        merged := merged || jsonb_build_object('expiredAt', match->>'expiredAt');
      end if;
    end if;
    next := next || jsonb_build_array(merged);
  end loop;

  new.plans := next;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.preserve_session_override_on_plan_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.session_count_override is null then
    return new;
  end if;
  if old.membership_plan_id is null then
    return new;
  end if;
  if new.membership_plan_id is not distinct from old.membership_plan_id then
    return new;
  end if;
  new.plans := public.stamp_plan_session_override(
    coalesce(new.plans, '[]'::jsonb),
    old.membership_plan_id,
    new.session_count_override,
    new.session_count_override_month
  );
  new.session_count_override := null;
  new.session_count_override_month := null;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.prevent_checkin_with_balance()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

begin

  if new.attendance_status = 'checked-in' and old.attendance_status is distinct from 'checked-in' then

    if exists (select 1 from public.clients where profile_id = new.client_id and has_outstanding_balance = true) then

      new.attendance_status := old.attendance_status;

      new.attendance_marked_at := old.attendance_marked_at;

    end if;

  end if;

  return new;

end;

$function$;

CREATE OR REPLACE FUNCTION public.prevent_membership_self_grant()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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

  -- Purchase record / intake entitlements â€” only ever written by the
  -- enroll-free-plan and stripe-webhook edge functions, both service role.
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
$function$;

CREATE OR REPLACE FUNCTION public.prevent_owner_only_client_field_edit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

begin

  if auth.role() = 'service_role' or public.current_user_role() in ('coach', 'owner') then

    return new;

  end if;



  if new.session_count_override is distinct from old.session_count_override then

    new.session_count_override := old.session_count_override;

  end if;

  if new.membership_paused is distinct from old.membership_paused then

    new.membership_paused := old.membership_paused;

  end if;

  if new.membership_paused_at is distinct from old.membership_paused_at then

    new.membership_paused_at := old.membership_paused_at;

  end if;

  if new.membership_paused_days is distinct from old.membership_paused_days then

    new.membership_paused_days := old.membership_paused_days;

  end if;

  if new.membership_freeze_ends_at is distinct from old.membership_freeze_ends_at then

    new.membership_freeze_ends_at := old.membership_freeze_ends_at;

  end if;

  if new.pending_plan_id is distinct from old.pending_plan_id then

    new.pending_plan_id := old.pending_plan_id;

  end if;

  if new.pending_plan_effective_at is distinct from old.pending_plan_effective_at then

    new.pending_plan_effective_at := old.pending_plan_effective_at;

  end if;

  if new.stripe_schedule_id is distinct from old.stripe_schedule_id then

    new.stripe_schedule_id := old.stripe_schedule_id;

  end if;

  if new.pending_plan_price_id is distinct from old.pending_plan_price_id then

    new.pending_plan_price_id := old.pending_plan_price_id;

  end if;

  if new.membership_cancels_at is distinct from old.membership_cancels_at then

    new.membership_cancels_at := old.membership_cancels_at;

  end if;



  return new;

end;

$function$;

CREATE OR REPLACE FUNCTION public.reject_coach_late_cancel_window()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  role text;
  starts timestamptz;
  old_starts timestamptz;
  close_hours integer := 4;
  sched jsonb;
  raw text;
  after_start_message constant text := 'Only Check-in and No Show are available after the session starts. Ask the owner.';
begin
  if auth.role() = 'service_role' or auth.uid() is null then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;

  role := public.current_user_role();
  if role is distinct from 'coach' then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;

  if tg_op = 'DELETE' then
    if old.date is null then
      return old;
    end if;
    starts := public.session_fee_starts_at(old.date, old.slot_min);
    if now() >= starts then
      raise exception using message = after_start_message, hint = 'coach-after-start-locked';
    end if;
    return old;
  end if;

  if new.date is null then
    return new;
  end if;

  select data -> 'scheduling' into sched
  from public.platform_settings
  where id = 'global';
  if sched is not null and sched ? 'noShowCancelHours' then
    raw := sched ->> 'noShowCancelHours';
    if raw ~ '^[0-9]+$' then
      close_hours := raw::integer;
    end if;
  end if;

  starts := public.session_fee_starts_at(new.date, new.slot_min);

  if tg_op = 'UPDATE' and old.date is not null then
    old_starts := public.session_fee_starts_at(old.date, old.slot_min);
    if now() >= old_starts then
      if new.attendance_status is distinct from old.attendance_status
         and coalesce(new.attendance_status, '') not in ('checked-in', 'attended', 'no-show') then
        raise exception using message = after_start_message, hint = 'coach-after-start-locked';
      end if;
      if new.date is distinct from old.date
         or new.slot_min is distinct from old.slot_min
         or (new.cancelled_at is not null and old.cancelled_at is null) then
        raise exception using message = after_start_message, hint = 'coach-after-start-locked';
      end if;
    end if;
  end if;

  if tg_op = 'INSERT' and now() >= starts then
    raise exception using message = after_start_message, hint = 'coach-after-start-locked';
  end if;

  if new.attendance_status = 'late-cancel'
     and (tg_op = 'INSERT' or old.attendance_status is distinct from 'late-cancel')
     and now() < starts
     and now() >= starts - make_interval(hours => close_hours) then
    raise exception using
      message = 'Late Cancel isn''t available within ' || close_hours::text || ' hours of the session. Ask the owner.',
      hint = 'coach-late-cancel-locked';
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.reject_lapsed_cash_membership()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  due text;
  today date := (timezone('America/Los_Angeles', now()))::date;
begin
  if new.plan_id is null or new.plan_id like 'single:%' then
    return new;
  end if;
  select e->>'renewalDueOn' into due
  from public.clients c
  cross join lateral jsonb_array_elements(coalesce(c.plans, '[]'::jsonb)) e
  where c.profile_id = new.client_id
    and e->>'planId' = new.plan_id
    and coalesce(e->>'status', '') = 'active'
    and e->>'paymentMethod' = 'cash'
  limit 1;
  if due is not null and btrim(due) <> '' and due::date <= today then
    raise exception 'This membership is unpaid. Record the cash, or have them pay in the app, before booking.';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.release_single_session_credit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if old.plan_id is not null
     and old.plan_id like 'single:%'
     and coalesce(old.attendance_status, '') not in ('checked-in', 'no-show') then
    update public.single_session_credits
       set booking_id = null
     where id = substr(old.plan_id, 8)::uuid
       and booking_id = old.id;
  end if;
  return old;
end;
$function$;

CREATE OR REPLACE FUNCTION public.reset_grace_when_balance_clear()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if coalesce(new.balance_cents, 0) >= 0 then
    new.grace_booking_used := false;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.stamp_plan_session_override(p_plans jsonb, p_plan text, p_override integer, p_month text)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  result jsonb := '[]'::jsonb;
  elem jsonb;
  stamped boolean := false;
  i integer;
  n integer;
begin
  if p_plan is null or p_override is null then
    return coalesce(p_plans, '[]'::jsonb);
  end if;
  n := jsonb_array_length(coalesce(p_plans, '[]'::jsonb));
  for i in 0 .. n - 1
  loop
    elem := p_plans -> i;
    if not stamped
       and coalesce(elem->>'status', '') = 'active'
       and elem->>'planId' = p_plan then
      if elem->>'maxSessionsOverride' is null then
        elem := elem || jsonb_strip_nulls(jsonb_build_object(
          'maxSessionsOverride', p_override,
          'maxSessionsOverrideMonth', p_month
        ));
      end if;
      stamped := true;
    end if;
    result := result || jsonb_build_array(elem);
  end loop;
  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_one_fitness_badge()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.membership_plan_id is not null then
    -- on conflict names the partial unique index
    -- (merit_badges_client_badge_active_uniq, which covers only rows where
    -- revoked_at is null), so re-buying while already holding the badge is
    -- a no-op rather than an error, and a client whose badge was revoked
    -- earlier can earn it again.
    insert into public.merit_badges (client_id, badge_key, earned_method)
    values (new.profile_id, 'one_fitness', 'automatic')
    on conflict (client_id, badge_key) where revoked_at is null do nothing;
  else
    -- revoked_by_user_id stays null on purpose: that is what distinguishes
    -- a system removal from a coach's one, which revoke-merit-badge and the
    -- Merit Badges tab both read.
    update public.merit_badges
       set revoked_at = now(),
           revoked_by_user_id = null
     where client_id = new.profile_id
       and badge_key = 'one_fitness'
       and revoked_at is null;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_single_session_credit_attendance()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  was_back boolean := coalesce(old.attendance_status, '') in ('early-cancel', 'late-cancel');
  is_back  boolean := coalesce(new.attendance_status, '') in ('early-cancel', 'late-cancel');
  cid uuid;
begin
  if new.plan_id is null or new.plan_id not like 'single:%' or was_back = is_back then
    return new;
  end if;
  cid := substr(new.plan_id, 8)::uuid;
  if is_back then
    update public.single_session_credits set booking_id = null where id = cid and booking_id = new.id;
  else
    update public.single_session_credits set booking_id = new.id where id = cid and booking_id is null;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.trg_log_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  who text;
begin
  if tg_op = 'INSERT' then
    perform public.log_activity('booked', 'booking', new.id::text,
      public.activity_subject(new.client_id),
      format('Session booked for %s on %s', public.activity_subject(new.client_id), to_char(new.date, 'Mon DD')),
      jsonb_build_object('date', new.date, 'slot_min', new.slot_min, 'session_type', new.session_type));
    return null;
  end if;

  who := public.activity_subject(new.client_id);

  -- Cancelled takes precedence: a cancellation that also moved the row is
  -- still a cancellation as far as anyone reading this is concerned.
  if old.cancelled_at is null and new.cancelled_at is not null then
    perform public.log_activity('cancelled', 'booking', new.id::text, who,
      format('Session cancelled for %s on %s', who, to_char(new.date, 'Mon DD')),
      jsonb_build_object('date', new.date, 'slot_min', new.slot_min, 'scope', new.cancellation_scope));
    return null;
  end if;

  if old.date is distinct from new.date or old.slot_min is distinct from new.slot_min then
    perform public.log_activity('moved', 'booking', new.id::text, who,
      format('Session moved for %s: %s → %s', who,
             to_char(old.date, 'Mon DD'), to_char(new.date, 'Mon DD')),
      jsonb_build_object('from_date', old.date, 'from_slot', old.slot_min,
                         'to_date', new.date, 'to_slot', new.slot_min));
    return null;
  end if;

  if old.attendance_status is distinct from new.attendance_status then
    perform public.log_activity('attendance', 'booking', new.id::text, who,
      format('%s marked %s for %s', who, coalesce(new.attendance_status, 'unmarked'), to_char(new.date, 'Mon DD')),
      jsonb_build_object('from', old.attendance_status, 'to', new.attendance_status));
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION public.trg_log_client_access()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  who text := public.activity_subject(new.profile_id);
  function_name text;
begin
  if old.membership_plan_id is distinct from new.membership_plan_id then
    select coalesce(data->>'name', new.membership_plan_id) into function_name
      from public.membership_plans where id = new.membership_plan_id;
    perform public.log_activity('edited', 'client', new.profile_id::text, who,
      case when new.membership_plan_id is null
        then format('%s''s access removed', who)
        else format('%s moved onto %s', who, coalesce(function_name, new.membership_plan_id)) end,
      jsonb_build_object('from', old.membership_plan_id, 'to', new.membership_plan_id));
  end if;

  if old.membership_paused is distinct from new.membership_paused then
    perform public.log_activity('edited', 'client', new.profile_id::text, who,
      format('%s''s membership %s', who,
             case when new.membership_paused then 'frozen' else 'unfrozen' end), null);
  end if;
  return null;
end;
$function$;
