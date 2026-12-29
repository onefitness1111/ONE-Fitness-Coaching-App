-- Draft only. Do not apply from this pull request.
--
-- A coach or studio unavailability covers gym-calendar dates and, on a
-- partial day, minutes from midnight in America/Los_Angeles. Any booking
-- whose session overlaps that window is refused, whoever writes it: the
-- client app, a coach or the owner booking for someone, a recurring
-- series, text booking, a waitlist offer, or book_single_session.
--
-- Dates and slot minutes are already gym wall-clock values, so this check
-- does not convert through UTC. An all-day block, including a legacy row
-- with no times, covers every slot that day. A start with no end runs
-- through midnight. Touching endpoints do not overlap: a session that
-- ends as the block starts stays bookable.
--
-- Cancelled rows are not checked. The owner cannot override this.

create or replace function public.coach_unavailability_covers(
  p_trainer uuid,
  p_date date,
  p_slot integer,
  p_duration integer
)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  entries jsonb;
  entry jsonb;
  start_day text;
  end_day text;
  day_text text;
  all_day boolean;
  start_min integer;
  end_min integer;
  duration integer;
  slot integer;
begin
  if p_trainer is null or p_date is null or p_slot is null then
    return false;
  end if;

  select coalesce(t.unavailability, '[]'::jsonb)
    into entries
  from public.trainers t
  where t.profile_id = p_trainer;

  if entries is null or jsonb_typeof(entries) is distinct from 'array' then
    return false;
  end if;

  day_text := to_char(p_date, 'YYYY-MM-DD');
  slot := p_slot;
  duration := greatest(coalesce(p_duration, 60), 1);

  for entry in select value from jsonb_array_elements(entries) loop
    start_day := coalesce(entry->>'startDate', entry->>'start_date', '');
    end_day := coalesce(nullif(entry->>'endDate', ''), nullif(entry->>'end_date', ''), start_day);
    if start_day = '' or day_text < start_day or day_text > end_day then
      continue;
    end if;

    all_day := coalesce((entry->>'allDay')::boolean, (entry->>'all_day')::boolean, false)
      or (
        nullif(entry->>'startMin', '') is null
        and nullif(entry->>'start_min', '') is null
        and nullif(entry->>'endMin', '') is null
        and nullif(entry->>'end_min', '') is null
      );
    if all_day then
      return true;
    end if;

    start_min := coalesce(
      nullif(entry->>'startMin', '')::integer,
      nullif(entry->>'start_min', '')::integer,
      0
    );
    end_min := coalesce(
      nullif(entry->>'endMin', '')::integer,
      nullif(entry->>'end_min', '')::integer,
      24 * 60
    );
    if start_min < slot + duration and end_min > slot then
      return true;
    end if;
  end loop;

  return false;
end;
$$;

revoke all on function public.coach_unavailability_covers(uuid, date, integer, integer) from public, anon;
grant execute on function public.coach_unavailability_covers(uuid, date, integer, integer) to authenticated, service_role;

create or replace function public.block_unavailable_coach_booking()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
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
$$;

revoke all on function public.block_unavailable_coach_booking() from public, anon, authenticated;

drop trigger if exists block_unavailable_coach_booking on public.bookings;
create trigger block_unavailable_coach_booking
  before insert or update of trainer_id, date, slot_min, duration_min, cancelled_at
  on public.bookings
  for each row
  execute function public.block_unavailable_coach_booking();
