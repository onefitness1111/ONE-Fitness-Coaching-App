# Unapplied watch sync migration

Do not apply this to live Supabase `rivhgutksyddeckieknc` until the owner approves it.

Accepted owner decision: no booking is required. A coach who starts the workout with a client may see that client's live watch sets. `watch_coach_start_unlocks_sets()` stays true.

Merging the pull request does not apply these files. They are outside `supabase/migrations`.

## Files

- `apply.sql` — backward-compatible live-set identity, clears, time and distance, and per-set workout-log merge.
- `rollback.sql` — restores the function bodies and uniqueness that were live on 2026-12-30.
- `test_local.sql` — synthetic checks. Run only against a local Postgres.

## Before this migration

`upsert_live_set` keeps its current arguments. One row exists per client, date, day, exercise, and set. A second workout on the same day reuses that row. `append_workout_log` replaces the whole log with the same id.

The watch and phone keep using those RPCs. A missing new argument is ignored by the current functions only after this migration adds optional arguments with defaults. Until then, clients must keep calling the current argument list.

## After this migration

Optional `p_attempt` scopes a live row to one workout attempt. Old callers that omit it still write the legacy row. A newer timestamp wins per field. A null value clears that field. `time` and `distance` are accepted. `append_workout_log` merges sets by `setLoggedAt` when both logs share an id, so one device cannot erase a newer set written by the other.

## Rollout

1. Ship the client that still calls the current RPCs and falls back safely.
2. Apply `apply.sql` on staging, then live, only after owner approval.
3. Confirm old app versions can still save a set and a workout log.
4. Only then rely on attempt-scoped rows and set merge.
