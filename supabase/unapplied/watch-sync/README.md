# Unapplied watch sync migration

Do not apply this to live Supabase until the owner approves it. Merging the pull request does not apply these files.

## Owner decision

Only the coach running the active session can see that client's live watch sets. Active means either:

- that coach's counting booking, inside the booking window, or
- that coach started the workout with `start_live_day`.

No booking is required. Any coach who can work with the client can start a session this way. The owner keeps access. The bound coach can finish for 2 hours after the attempt finishes, or for 2 hours after an open attempt expires.

A coach cannot see a private watch workout merely because they start a later session. An idle private attempt is hidden from coaches. The client can still reopen that unfinished attempt after a quiet gap, such as a 30-minute cardio block, until the attempt expires.

## Files

- `apply.sql` — attempt-bound watch store, authorization, rollback-safe guards.
- `rollback.sql` — turns watch sync off, keeps retained watch rows private, restores ordinary phone logging.
- `real_live_schema.sql` — live-derived schema fixture. No client data.
- `test_adversarial.sql`, `test_post_rollback.sql`, `test_pgrst_and_concurrency.py` — local checks only.
- `contract_dart.json`, `contract_swift.json` — request bodies emitted by the real Dart and Swift builders.

## Idle rule

Coach discovery uses the 30-minute liveness rule. The client reopening the phone gets the same open attempt back after a longer quiet gap. A new attempt id after more than 30 idle minutes on an unbound attempt starts a separate workout.

## closeOtherDays

A direct table close of a run that still has an open watch attempt is ignored. `watch_close_other_days` returns the days it kept open, and the session screen keeps those days marked live.
