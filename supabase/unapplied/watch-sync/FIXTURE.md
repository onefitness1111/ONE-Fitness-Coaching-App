# Local live-schema fixture

`live_schema_fixture.sql` is a local copy of the workout-sync catalog on project `rivhgutksyddeckieknc`, read on 2026-12-30. It contains no client rows and no secrets.

Live Postgres reported `17.6`. The fixture uses the live columns, the legacy unique constraint on `live_set_logs`, the partial unique index `live_day_runs_open_uniq`, RLS policies, and the live function bodies for `upsert_live_set`, `append_workout_log`, `start_live_day`, `end_live_logs`, `end_open_live_days`, `close_stale_live_days`, and `patch_client_record`.

`live_set_logs.attempt_id` already exists on live, with a non-unique index. The unique key is still `(client_id, log_date, day_id, exercise_name, set_num)`.

## Stubbed

These live objects were not copied. They do not decide live-set or workout-log merge behavior:

- `client_records_copy_tips`
- `protect_challenge_badges`
- `client_records_preserve_signatures`
- `client_records_stamp_measurement`
- `client_records_stamp_swap`
- `prevent_client_ai_draft_self_approve`
- `dashboard_bootstrap`
- `client_last_log_on`

`profiles` keeps `id`, `role`, and `deleted_at`. `clients` keeps `profile_id`. `patch_client_record` accepts only `workoutLogs`, `savedPrograms`, and `programDays` in this fixture.
