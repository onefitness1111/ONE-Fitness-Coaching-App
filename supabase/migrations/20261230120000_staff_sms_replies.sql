-- Staff SMS replies. A phone saved on an owner or coach is staff, even
-- when the same number is on more than one staff profile. A client match
-- still wins when exactly one client has that number.
--
-- staff_sms_forwards records each client message texted to a staff phone
-- so a later @Name reply can post in the same thread (Coach Chris vs
-- Business Chat). Service role only. No coach-assignment field is used.
--
-- Not applied to the live database by this change. Apply this migration
-- before deploying twilio-inbound, sms-inbound, and chat-auto-reply-sms.

-- ---------------------------------------------------------------------------
-- Phone match for an inbound text.
-- One match is used. Several matches with exactly one client: that client.
-- Several staff profiles and no unique client: staff (prefer the owner).
-- Otherwise null — we do not guess between clients.
-- ---------------------------------------------------------------------------

create or replace function public.profile_id_for_sms(raw_phone text)
returns uuid
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  digits text := regexp_replace(coalesce(raw_phone, ''), '[^0-9]', '', 'g');
  tail text;
  ids uuid[];
  client_ids uuid[];
  staff_ids uuid[];
  owner_ids uuid[];
begin
  if length(digits) < 7 then
    return null;
  end if;
  tail := right(digits, least(10, length(digits)));
  select
    array_agg(p.id),
    array_agg(p.id) filter (where p.role = 'client'),
    array_agg(p.id) filter (where p.role in ('owner', 'coach')),
    array_agg(p.id) filter (where p.role = 'owner')
  into ids, client_ids, staff_ids, owner_ids
  from public.profiles p
  where p.deleted_at is null
    and right(regexp_replace(coalesce(p.phone, ''), '[^0-9]', '', 'g'), length(tail)) = tail;
  if ids is null or cardinality(ids) = 0 then
    return null;
  end if;
  if cardinality(ids) = 1 then
    return ids[1];
  end if;
  if client_ids is not null and cardinality(client_ids) = 1 then
    return client_ids[1];
  end if;
  -- Shared staff numbers (owner + coach) are staff, never unknown leads.
  if (client_ids is null or cardinality(client_ids) = 0)
     and staff_ids is not null and cardinality(staff_ids) > 0 then
    if owner_ids is not null and cardinality(owner_ids) > 0 then
      return owner_ids[1];
    end if;
    return staff_ids[1];
  end if;
  return null;
end;
$$;

revoke all on function public.profile_id_for_sms(text) from public, anon, authenticated;
grant execute on function public.profile_id_for_sms(text) to service_role;

-- ---------------------------------------------------------------------------
-- Each text of a client's message to a staff phone.
-- ---------------------------------------------------------------------------

create table if not exists public.staff_sms_forwards (
  id uuid primary key default gen_random_uuid(),
  staff_phone text not null,
  staff_profile_id uuid references public.profiles (id) on delete set null,
  client_id uuid not null references public.profiles (id) on delete cascade,
  conversation_id uuid references public.conversations (id) on delete set null,
  conversation_kind text not null check (conversation_kind in ('coach', 'business')),
  coach_id uuid references public.profiles (id) on delete set null,
  twilio_sid text,
  created_at timestamptz not null default now()
);

comment on table public.staff_sms_forwards is
  'A client message texted to a staff phone. Used so a staff @Name reply posts in the same coach or business thread. Service role only.';

comment on column public.staff_sms_forwards.staff_phone is
  'Last 10 digits of the staff phone that received the forward.';

comment on column public.staff_sms_forwards.conversation_kind is
  'coach when the forwarded message was in a coach thread; business for Business Chat.';

create index if not exists staff_sms_forwards_phone_client_idx
  on public.staff_sms_forwards (staff_phone, client_id, created_at desc);

create index if not exists staff_sms_forwards_phone_created_idx
  on public.staff_sms_forwards (staff_phone, created_at desc);

alter table public.staff_sms_forwards enable row level security;

revoke all on table public.staff_sms_forwards from public, anon, authenticated;
revoke maintain on table public.staff_sms_forwards from anon, authenticated;
grant all on table public.staff_sms_forwards to service_role;
