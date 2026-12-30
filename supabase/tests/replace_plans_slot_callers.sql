-- Each replace_client_plans_locked caller writes its real p_slot payload.
-- Local tests only.

create or replace function public.slot_client(p_id uuid)
returns void
language plpgsql
as $$
begin
  insert into public.profiles (id, role, name)
  values (p_id, 'client', 'Slot')
  on conflict (id) do nothing;
  insert into public.clients (
    profile_id, membership_plan_id, stripe_subscription_id, stripe_customer_id,
    membership_cancels_at, pending_plan_id, pending_plan_effective_at, stripe_schedule_id,
    billing_anchor_day, session_count_override, session_count_override_month, plans
  ) values (
    p_id, 'mem', 'sub_keep', 'cus_keep',
    '2027-01-15', 'pending', '2027-02-01', 'sched_keep',
    9, 4, '2026-12',
    '[{"planId":"mem","status":"active","startDate":"2026-12-01","entryId":"slot-mem"}]'
  )
  on conflict (profile_id) do update set
    membership_plan_id = excluded.membership_plan_id,
    stripe_subscription_id = excluded.stripe_subscription_id,
    stripe_customer_id = excluded.stripe_customer_id,
    membership_cancels_at = excluded.membership_cancels_at,
    pending_plan_id = excluded.pending_plan_id,
    pending_plan_effective_at = excluded.pending_plan_effective_at,
    stripe_schedule_id = excluded.stripe_schedule_id,
    billing_anchor_day = excluded.billing_anchor_day,
    session_count_override = excluded.session_count_override,
    session_count_override_month = excluded.session_count_override_month,
    plans = excluded.plans;
end;
$$;

create or replace function public.slot_write(p_id uuid, p_slot jsonb)
returns void
language plpgsql
as $$
declare
  current_plans jsonb;
begin
  perform public.slot_client(p_id);
  select plans into current_plans from public.clients where profile_id = p_id;
  perform public.replace_client_plans_locked(p_id, current_plans, current_plans, p_slot);
end;
$$;

-- Dart updateClientPlans, apply-membership-defaults, backfill, owner terms,
-- rollover, freeze, cancel secondary, admin period path, webhook period writes.
select public.slot_write('00000000-0000-0000-0000-00000000d001', null);
do $$
begin
  if (select billing_anchor_day from public.clients where profile_id = '00000000-0000-0000-0000-00000000d001') is distinct from 9
     or (select pending_plan_effective_at from public.clients where profile_id = '00000000-0000-0000-0000-00000000d001') is distinct from '2027-02-01'
     or (select session_count_override from public.clients where profile_id = '00000000-0000-0000-0000-00000000d001') is distinct from 4 then
    raise exception 'null p_slot changed a column';
  end if;
end $$;

-- record-cash-purchase
select public.slot_write(
  '00000000-0000-0000-0000-00000000d002',
  '{"session_count_override":null,"session_count_override_month":null,"membership_plan_id":"mem2","stripe_subscription_id":null,"membership_cancels_at":null,"billing_anchor_day":15}'::jsonb
);
do $$
begin
  if (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d002') is distinct from 'mem2'
     or (select billing_anchor_day from public.clients where profile_id = '00000000-0000-0000-0000-00000000d002') is distinct from 15
     or (select stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d002') is not null
     or (select membership_cancels_at from public.clients where profile_id = '00000000-0000-0000-0000-00000000d002') is not null
     or (select session_count_override from public.clients where profile_id = '00000000-0000-0000-0000-00000000d002') is not null
     or (select session_count_override_month from public.clients where profile_id = '00000000-0000-0000-0000-00000000d002') is not null
     or (select pending_plan_effective_at from public.clients where profile_id = '00000000-0000-0000-0000-00000000d002') is distinct from '2027-02-01' then
    raise exception 'record-cash-purchase slot payload was not applied';
  end if;
end $$;

-- change-membership-plan immediate
select public.slot_write(
  '00000000-0000-0000-0000-00000000d003',
  '{"membership_plan_id":"mem2","pending_plan_id":null,"stripe_schedule_id":null}'::jsonb
);
do $$
begin
  if (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d003') is distinct from 'mem2'
     or (select pending_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d003') is not null
     or (select stripe_schedule_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d003') is not null
     or (select billing_anchor_day from public.clients where profile_id = '00000000-0000-0000-0000-00000000d003') is distinct from 9 then
    raise exception 'change-membership-plan slot payload was not applied';
  end if;
end $$;

-- cancel-membership immediate slot cancel
select public.slot_write(
  '00000000-0000-0000-0000-00000000d004',
  '{"membership_plan_id":null,"stripe_subscription_id":null,"membership_cancels_at":null,"pending_plan_id":null,"pending_plan_effective_at":null,"stripe_schedule_id":null}'::jsonb
);
do $$
begin
  if (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d004') is not null
     or (select stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d004') is not null
     or (select membership_cancels_at from public.clients where profile_id = '00000000-0000-0000-0000-00000000d004') is not null
     or (select pending_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d004') is not null
     or (select pending_plan_effective_at from public.clients where profile_id = '00000000-0000-0000-0000-00000000d004') is not null
     or (select stripe_schedule_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d004') is not null
     or (select billing_anchor_day from public.clients where profile_id = '00000000-0000-0000-0000-00000000d004') is distinct from 9 then
    raise exception 'cancel-membership slot payload was not applied';
  end if;
end $$;

-- admin-cancel-membership immediate
select public.slot_write(
  '00000000-0000-0000-0000-00000000d005',
  '{"membership_plan_id":"pack","stripe_subscription_id":null,"membership_cancels_at":null,"pending_plan_id":null,"pending_plan_effective_at":null,"stripe_schedule_id":null}'::jsonb
);
do $$
begin
  if (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d005') is distinct from 'pack'
     or (select pending_plan_effective_at from public.clients where profile_id = '00000000-0000-0000-0000-00000000d005') is not null
     or (select stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d005') is not null then
    raise exception 'admin-cancel-membership slot payload was not applied';
  end if;
end $$;

-- stripe-webhook linkSubscription
select public.slot_write(
  '00000000-0000-0000-0000-00000000d006',
  '{"stripe_subscription_id":"sub_linked"}'::jsonb
);
do $$
begin
  if (select stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d006') is distinct from 'sub_linked'
     or (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d006') is distinct from 'mem' then
    raise exception 'stripe-webhook link payload was not applied';
  end if;
end $$;

-- stripe-webhook composePlanGrant
select public.slot_write(
  '00000000-0000-0000-0000-00000000d007',
  '{"stripe_customer_id":"cus_new","membership_plan_id":"mem2","stripe_subscription_id":"sub_new","membership_cancels_at":null,"billing_anchor_day":15}'::jsonb
);
do $$
begin
  if (select stripe_customer_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d007') is distinct from 'cus_new'
     or (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d007') is distinct from 'mem2'
     or (select stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d007') is distinct from 'sub_new'
     or (select membership_cancels_at from public.clients where profile_id = '00000000-0000-0000-0000-00000000d007') is not null
     or (select billing_anchor_day from public.clients where profile_id = '00000000-0000-0000-0000-00000000d007') is distinct from 15 then
    raise exception 'stripe-webhook grant payload was not applied';
  end if;
end $$;

-- stripe-webhook revokePlanGrant
select public.slot_write(
  '00000000-0000-0000-0000-00000000d008',
  '{"membership_plan_id":null,"stripe_subscription_id":null,"membership_cancels_at":null,"billing_anchor_day":null}'::jsonb
);
do $$
begin
  if (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d008') is not null
     or (select stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d008') is not null
     or (select membership_cancels_at from public.clients where profile_id = '00000000-0000-0000-0000-00000000d008') is not null
     or (select billing_anchor_day from public.clients where profile_id = '00000000-0000-0000-0000-00000000d008') is not null
     or (select stripe_customer_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d008') is distinct from 'cus_keep' then
    raise exception 'stripe-webhook revoke payload was not applied';
  end if;
end $$;

-- stripe-webhook subscription ended
select public.slot_write(
  '00000000-0000-0000-0000-00000000d009',
  '{"membership_plan_id":null,"stripe_subscription_id":null,"membership_cancels_at":null}'::jsonb
);
do $$
begin
  if (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d009') is not null
     or (select stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d009') is not null
     or (select membership_cancels_at from public.clients where profile_id = '00000000-0000-0000-0000-00000000d009') is not null
     or (select pending_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d009') is distinct from 'pending' then
    raise exception 'stripe-webhook ended payload was not applied';
  end if;
end $$;

-- stripe-webhook scheduled plan change
select public.slot_write(
  '00000000-0000-0000-0000-00000000d010',
  '{"membership_plan_id":"mem2","pending_plan_id":null,"stripe_schedule_id":null}'::jsonb
);
do $$
begin
  if (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d010') is distinct from 'mem2'
     or (select pending_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d010') is not null
     or (select stripe_schedule_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d010') is not null
     or (select pending_plan_effective_at from public.clients where profile_id = '00000000-0000-0000-0000-00000000d010') is distinct from '2027-02-01' then
    raise exception 'stripe-webhook scheduled-change payload was not applied';
  end if;
end $$;

-- enroll-free-plan
select public.slot_write(
  '00000000-0000-0000-0000-00000000d011',
  '{"membership_plan_id":"free"}'::jsonb
);
do $$
begin
  if (select membership_plan_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d011') is distinct from 'free'
     or (select stripe_subscription_id from public.clients where profile_id = '00000000-0000-0000-0000-00000000d011') is distinct from 'sub_keep' then
    raise exception 'enroll-free-plan slot payload was not applied';
  end if;
end $$;

-- Unknown keys are refused.
do $$
begin
  begin
    perform public.slot_write('00000000-0000-0000-0000-00000000d012', '{"not_a_slot_column":1}'::jsonb);
    raise exception 'unknown slot key was accepted';
  exception
    when others then
      if sqlerrm not like 'Unknown plans slot key:%' then
        raise;
      end if;
  end;
end $$;

select 'replace plans slot callers passed' as result;
