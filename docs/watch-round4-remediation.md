# Watch round 4 remediation — items 5, 6, 7, 9, and matching tests

Audited commit: `714582ae1f111903c1992b6acd671a6d10d002e9`

This run does not change SQL authorization, attempt-joining, or capability logic (items 1–4 and 8).

Status values: `fixed`, `partial`, `deferred`, `unchanged`.

The checklist was written before the fixes. Tests below exercise `SessionEngine`, `OutboxQueue`, `WatchSyncCoordinator`, `LiveReconcile`, `ProgramParser`, and `LiveLogOutbox`. `WatchSessionStore` and `BackendClient` still live in the watch app target, so package tests call the same production helpers the store uses rather than instantiating `WatchSessionStore` itself.

| ID | Bullet | Code | Test | Status |
| --- | --- | --- | --- | --- |
| 5.1 | Durable unique operation identity and revision | `Rules.swift` `queueLiveLogOp`; `SessionEngine.queue` | `testRevisionDoesNotRestartAfterAck` | fixed |
| 5.2 | Acknowledge only the exact submitted operation | `SessionEngine.markSynced` matches `opId` and `revision` | `testStaleAckDoesNotRemoveNewerRevision` | fixed |
| 5.3 | Remove rejected ops from engine and outbox | `WatchSessionStore.flushOutbox` calls `dropRejected`; `OutboxQueue.quarantine` | `testRejectedOpLeavesEngineAndOutbox` | partial |
| 5.4 | Do not resurrect quarantined ops on persist | `WatchSessionStore.persist` drops rejected ops before `absorbEngine`; `enqueue` skips dead-letter ids | `testPersistDoesNotResurrectQuarantinedOp` | partial |
| 5.5 | Preserve ops added during flush | Coordinator acks by exact id; store flushes again if the queue is still non-empty | `testEditQueuedDuringFlushStaysOnTheCoordinatorQueue` | fixed |
| 5.6 | Retain rejected changes for review | Dead letters stay on the persisted queue | `testRejectedOpLeavesEngineAndOutbox` | partial |
| 5.7 | Account isolation during sign-out and in-flight HTTP | Coordinator still checks generation after flush; store rechecks generation after HTTP | `testAccountSwitchDuringFlushDoesNotApplyTheOldReport` | partial |
| 5.8 | Synced only when pending work is accepted | `refreshStatus` stays `actionRequired` when dead letters exist | existing coordinator status tests | partial |
| 6.1 | Carry per-field stamps and clears | `ProgramParser.log`, `SessionEngine.applyRemoteValue` | `testParserAndEngineKeepFieldStampsAndClears` | fixed |
| 6.2 | Distinguish omitted fields from intentional clears | `LiveReconcile.apply` uses `*_cleared` flags | `testUpsertAppliesAuthoritativeServerRow` | fixed |
| 6.3 | Intentional weight clears are not preserved | `session_logger_view.dart` clears weight only on a watch-shared attempt | none dedicated | partial |
| 6.4 | Stale values cannot revive a newer clear | remote apply ignores older stamps; undo stamps local clears | `testStaleRemoteDoesNotReviveUndoClear` | fixed |
| 6.5 | Consume the server stored row | `BackendClient.upsert` returns the JSON body; store applies `LiveReconcile` | `testUpsertAppliesAuthoritativeServerRow` | partial |
| 6.6 | Same merge rules on Swift, Dart, and SQL | Dart `_applyRow` now honors clear flags; SQL merge was not rerun this turn | `watch_merge_vectors_test.dart` helper path only | partial |
| 6.7 | Concurrent edits, clears, undo, offline, finish merges | engine and reconcile tests cover clears and undo; finish merge vectors were not rerun through SQL | `testStaleRemoteDoesNotReviveUndoClear` | partial |
| 7.1 | Ack the current Dart queue by exact id/revision | `LiveLogOutbox.flush` reloads and matches `opId`/`revision` | `watch_outbox_postgrest_test.dart` | fixed |
| 7.2 | Recheck account after awaits | flush compares user and generation after send and reprobe | existing outbox tests | partial |
| 7.3 | Drain entries added during a flush | flush starts again when new ops appeared | existing outbox tests | partial |
| 7.4 | Persist retries, backoff, and held state | `tries`, `held`, and `retryAt` are saved; timer flush respects `retryAt` | `retry metadata is not sent to the watch RPC` | partial |
| 7.5 | No missing edits, duplicates, or false Synced | ack removes only the submitted id/revision | existing outbox tests | partial |
| 7.6 | Outages and account switch on phone, web, Android | same Dart outbox; no separate web/Android run | existing outbox tests | partial |
| 9.1 | Phone start initializes Watch boxing | `applyRemoteStart` creates `BoxingSession` from `day.boxing` | `testPhoneStartBoxingClockComesFromTheDay` | partial |
| 9.2 | Log actual rounds and durations | existing boxing completion path; phone-start now creates the session | `testBoxingManualCompletionCountsOnlyFinishedRounds` | partial |
| 9.3 | Timers survive navigation and reopen | snapshot restore already stored boxing and exercise timers | `testPauseResumeAndWallClockRestSurviveASimulatedWristDown` | unchanged |
| 9.4 | No automatic logging of suggestions | placeholders still require Log Set | `testPlaceholdersAreNotLoggedUntilConfirm` | unchanged |
| 9.5 | Recall, Log Set, undo, sides, supersets, rest | existing engine rules | existing WorkoutKit tests | unchanged |
| 9.6 | Canonical pounds and carry-over | existing rules | existing WorkoutKit tests | unchanged |
| 9.7 | HealthKit activity type and one workout | phone start and local start pass `.boxing` for boxing days | none that launches HealthKit | partial |
| 9.8 | Watch UI and icons unchanged | no view or asset edits | inspection | unchanged |
| 10.1 | Full Flutter suite on `dd3cfed` and this head | baseline 2598 passed / 69 failed; head 2630 passed / 69 failed; same 69 failure names | comparison | fixed |
| 10.2 | Real store/engine/backend integration tests | engine, queue, coordinator, parser, reconcile tests added; `WatchSessionStore` itself is not instantiated | `WatchRuntimeTests` | partial |
| 10.3 | Flush races, rejects, stale acks, account change, token expiry, rollback, concurrent edits | covered in pieces by existing and new tests | `WatchRuntimeTests`, coordinator tests, Dart outbox tests | partial |
| 10.4 | SQL/PostgREST negative authorization | items 1–4 deferred | none | deferred |
| 10.5 | Morning private then evening coach | item 2 deferred | none | deferred |
| 10.6 | Independent same-day workouts and delayed finish | item 4 deferred | none | deferred |
| 10.7 | Identical merge outcomes through Swift, Dart, and SQL | Dart and Swift helper vectors still pass; SQL path not rerun | `watch_merge_vectors_test.dart`, `MergeVectorTests` | partial |
| 10.8 | Production-equivalent grants | deferred | none | deferred |
| 10.9 | `test_deadlock.sh` | deferred | none | deferred |
| 10.10 | Older and current apps against migrated databases | deferred | none | deferred |
| 10.11 | Migration and rollback on a production-equivalent database | deferred | none | deferred |

## Server contract

`watch_upsert_own_set` already returns `jsonb`. The watch client now reads that body. No SQL change was made. If the returned object is not a `watch_live_sets` row with `reps_at`, `weight_at`, `time_at`, `distance_at`, and the four `*_cleared` flags, the client cannot apply the authoritative row and the next live pull remains the fallback.

## Evidence

- Swift WorkoutKit: 128 passed, 0 failed.
- Flutter watch tests: 36 passed, 0 failed.
- Full Flutter on `dd3cfed`: 2598 passed, 69 failed.
- Full Flutter on this head: 2630 passed, 69 failed. The 69 failure names match the baseline. No new Flutter failure was introduced.
- watchOS simulator build: succeeded.
- iOS simulator build: succeeded.
- Physical device tests were not run.
