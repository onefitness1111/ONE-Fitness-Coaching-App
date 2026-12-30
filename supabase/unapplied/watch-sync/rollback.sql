-- Drops only the additive watch objects. Legacy rows, constraints, and
-- functions are left as they were. No live_set_logs row is deleted.

drop function if exists public.watch_open_attempt(uuid, date, text);
drop function if exists public.watch_append_own_log(jsonb);
drop function if exists public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean);
drop function if exists public.upsert_watch_live_set(uuid, date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean);
drop function if exists public.append_watch_workout_log(uuid, jsonb);
drop function if exists public.watch_sync_capability();
drop function if exists public.merge_workout_log(jsonb, jsonb);
drop function if exists public.merge_workout_set(jsonb, jsonb);
drop function if exists public.watch_field_absent(jsonb, text);
drop function if exists public.watch_parse_ts(text);
drop table if exists public.watch_live_sets;
drop table if exists public.watch_attempt_runs;
