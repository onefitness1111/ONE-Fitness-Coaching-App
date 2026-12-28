-- Draft only. Do not apply from this pull request.
-- Regular client bookings require the free physical assessment first.
-- Holding a membership or package is no longer enough on its own.
-- Clients who already booked a session stay able to book.
-- Staff bookings are unchanged. Purchases are not blocked by this function.

create or replace function public.enforce_physical_assessment_booking()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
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
$$;
