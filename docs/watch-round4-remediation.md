# Watch round 4 remediation — items 5, 6, 7, 9, and matching tests

Audited commit: `714582ae1f111903c1992b6acd671a6d10d002e9`
Previous client head: `c9e4efa6fde3cbf66d1019180f21b1ab9cf88fe2`

This run does not change SQL authorization, attempt-joining, or capability logic (items 1–4 and 8). The backend stays behind `WatchBackend`.

Status values: `fixed`, `partial`, `deferred`, `unchanged`.

`WatchRuntime` owns session, timer, auth, restore, finish, and sync state. `WatchSessionStore` forwards to that runtime and does not copy state back and forth.

## Phone held-op choice

The iPhone UI is unchanged. A rejected watch-shared Dart op stays on disk as `held`. It is retried after the next successful capability check (`LiveLogOutbox.retryHeldAfterCapability`). The finished workout save still writes the local set values, so a held live upsert does not drop the set from the saved log. No Retry/Dismiss screen was added on the phone.

Non-watch Dart ops keep the `dd3cfed` behavior: a permanent failure is dropped, and `preservedCompletedWeight` still keeps a previous weight when the incoming value is empty.

## HealthKit

The iPhone app does not write HealthKit workouts. `WatchBridge` only calls `HKHealthStore.startWatchApp`. The watch is the only writer. The unused `hk-phone-saved-*` flag was removed. Each attempt is recorded once under `hk-saved-<attemptId>`. Sign-out discards an unfinished watch workout.

| ID | Bullet | Code | Test | Status |
| --- | --- | --- | --- | --- |
| 5.1 | Durable unique operation identity and revision | `Rules.swift` `queueLiveLogOp`; Dart persisted revision | `testRevisionDoesNotRestartAfterAck`, `revision does not restart after the queue drains` | fixed |
| 5.2 | Acknowledge only the exact submitted operation | `SessionEngine.markSynced` | `testStaleAckDoesNotRemoveNewerRevision` | fixed |
| 5.3 | Remove rejected ops from engine and outbox | `WatchRuntime.flush` drops rejected ops | `testRejectedOpStaysRejectedAfterRestart` | fixed |
| 5.4 | Do not resurrect quarantined or acknowledged ops | `dropRejected`, `dropAcknowledged`, persist skips absorb while flush is in flight | `testPersistDuringFlushDoesNotResurrectASentOp` | fixed |
| 5.5 | Preserve ops added during flush | `WatchRuntime.flush` drains again after the in-flight send | `testOpAddedDuringFlushIsDrainedWithoutASecondManualFlush` | fixed |
| 5.6 | Retain rejected changes for review | Watch Retry/Dismiss; phone held ops stay durable | `testRetryDeadLettersPutsTheExactOpsBackOnTheQueue`, `held watch ops retry only after a successful capability check` | fixed |
| 5.7 | Account isolation during sign-out and in-flight HTTP | generation checks after flush and Dart awaits | `testAccountSwitchDuringFlushDoesNotApplyOldAck` | fixed |
| 5.8 | Synced only when pending work is accepted | `.heldChanges` vs `.actionRequired` | `testRejectedChangesUseHeldStatusNotReconnect` | fixed |
| 6.1 | Carry per-field stamps and clears | `SessionEngine.stampLoggedFields` | `testLogSetStampsOnlyFieldsThatWereEntered` | fixed |
| 6.2 | Distinguish omitted fields from intentional clears | enqueue queues a nil clear | `testEditingALoggedSetAndClearingWeightQueuesAClear` | fixed |
| 6.3 | Intentional weight clears | watch-shared phone clear stays; non-watch `preservedCompletedWeight` matches main | `test/workout_logging_program_fixes_test.dart` | unchanged |
| 6.4 | Stale values cannot revive a newer clear | authoritative apply respects local stamps | `testNewerLocalRepsSurviveOlderAuthoritativeRow` | fixed |
| 6.5 | Consume the server stored row | `FlushReport.sentRows` pairs each row with its op | `testFlushPairsStoredRowWithTheSubmittedOp` | fixed |
| 6.6 | Same merge rules on Swift and Dart | live controller applies older then newer | `merge vectors apply older then newer through the live controller` | partial |
| 6.7 | Concurrent edits, clears, undo, offline, finish | engine and controller tests | `testMergeVectorsApplyOlderThenNewerThroughTheEngine` | partial |
| 7.1 | Ack the current Dart queue by exact id/revision | `LiveLogOutbox.flush` | `watch_outbox_postgrest_test.dart` | fixed |
| 7.2 | Recheck account after awaits | `_userId` and generation after send and reprobe | `account change during send does not ack the old queue` | fixed |
| 7.3 | Drain entries added during a flush | flush starts again when new ops appeared | `an op added during flush is drained` | fixed |
| 7.4 | Persist retries, backoff, and held state | `retryAt` remaining time schedules the next flush | existing outbox tests | fixed |
| 7.5 | No missing edits, duplicates, or false Synced | ack removes only the submitted id/revision | existing outbox tests | fixed |
| 7.6 | Outages and account switch | `LiveLogOutbox.onAccountChanged` | existing outbox tests | partial |
| 9.1 | Phone start initializes Watch boxing | `applyRemoteStart` and `applyPrograms` | `testPhoneStartBoxingUsesRuntimeApplyRemoteStart`, `testProgramsArrivalConsumesAPendingPhoneStart` | fixed |
| 9.2 | Log actual rounds and durations | `finishBoxingDay` does not count a round twice | `testFinishBoxingDayDoesNotCountTheLastRoundTwice` | fixed |
| 9.3 | Timers survive navigation and reopen | `WatchRuntime` persists boxing and exercise timers | `testBoxingTimerSurvivesPersistAndRestore`, `testRestoreLoadsPrefsAndExerciseTimerFromTheVault` | fixed |
| 9.4 | No automatic logging of suggestions | placeholders still require Log Set | `testPlaceholdersAreNotLoggedUntilConfirm` | unchanged |
| 9.5 | Recall, Log Set, undo, sides, supersets, rest | existing engine rules | existing WorkoutKit tests | unchanged |
| 9.6 | Canonical pounds and carry-over | existing rules | existing WorkoutKit tests | unchanged |
| 9.7 | HealthKit activity type and one workout | watch-only writer; boxing drill uses boxing | `testHealthRecordsAnAttemptOnceWithoutAPhoneSavedFlag`, `testBoxingDrillWithoutDayClockStillUsesBoxingActivity` | fixed |
| 9.8 | Watch UI and icons unchanged | rejected-changes screen uses Pure Type | inspection | fixed |
| 10.1 | Full Flutter suite on `dd3cfed` and this head | main 2633 passed / 59 failed; head 2675 passed / 59 failed; same failure names | comparison below | fixed |
| 10.2 | Real runtime/engine/backend tests | `WatchRuntime` tests with injected backend | `ClientReviewDefectTests` | fixed |
| 10.3 | Flush races, rejects, stale acks, account change | runtime and Dart tests | `ClientReviewDefectTests`, `watch_live_controller_test.dart` | fixed |
| 10.4–10.11 | SQL, grants, deadlock, migration | deferred | none | deferred |

SQL merge vectors were not rerun. Physical device tests were not run.

## Evidence

- Swift WorkoutKit: 163 passed, 0 failed.
- Full Flutter on `dd3cfed` in this environment: 2633 passed, 59 failed.
- Full Flutter on this head: 2675 passed, 59 failed. The 59 failure names match main. No new Flutter failure was introduced.
- watchOS simulator build: succeeded.
- iOS simulator build: succeeded.
- Physical device, VoiceOver, and HealthKit on hardware were not run.
