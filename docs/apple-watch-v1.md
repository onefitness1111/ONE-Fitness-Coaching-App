# ONE Fitness Apple Watch workout app — V1

Draft for owner review. Do not merge, deploy, or apply live backend changes from this note.

## Architecture

Native watchOS SwiftUI app, companion to the existing Flutter iPhone app.

- Shared workout rules live in `ios/ONEFitnessWorkoutKit` and mirror the iPhone logger: set completion, rest parsing, supersets, canonical pounds, last-performance recall, and newest-timestamp live-set merge.
- The watch talks to the existing Supabase project with the signed-in user's access token. It never stores a password. The iPhone sends the current session over Watch Connectivity after sign-in.
- Sets save locally first, then queue `upsert_live_set`. Offline edits stay pending until the network returns.
- HealthKit runs a strength-training workout session on the watch for heart rate, elapsed time, and estimated calories. Watch Connectivity carries workout identity and auth. The iPhone does not start HealthKit mirroring.
- Start Workout on the iPhone looks the same. A hidden hook sends the open attempt to a paired watch. With no watch paired, the phone does nothing extra.
- The watch opens that same attempt at the first unfinished exercise. Sets, edits, and undos sync through the existing live-set rows. Finish on either device ends the other. The saved log uses the shared attempt id, so a second save replaces the first instead of duplicating the workout.
- The phone sends only its current access token. It does not send the phone refresh token. The watch never refreshes that token, so it cannot sign the iPhone out. Phone sign-out clears the watch session. A separate watch session is an unapplied later step in `supabase/unapplied/watch-session/`.
- The exercise screen shows a centered equipment icon row under the exercise name. Icons are white line art with no gold. The mapping lives in `EquipmentMap`. These icons stay on the watch. This PR does not change the phone.

## Minimum versions

- Watch: watchOS 10 or later. Series 6 and later, SE (2nd generation) and later, and Ultra models are the practical install base in 2026. Series 4, Series 5, and SE (1st generation) stop at watchOS 10.
- iPhone companion: existing iOS 15 deployment target is unchanged. Watch Connectivity works on that target. The phone app does not start workout mirroring.
- Independent watch use: cellular or Wi-Fi, plus a previously downloaded program.

## Owner prerequisites

1. Sign with team `TYLF59NMJR`. The watch App ID is `com.onefitness.onefitness.watchkitapp`. The iPhone App ID stays `com.onefitness.onefitness`.
2. Enable HealthKit on the watch App ID. Watch Connectivity is a framework, not an App ID capability, so there is nothing to turn on for it.
3. With Automatically manage signing, Xcode can register the watch App ID and create its profile on the first signed build, if the signed-in account is allowed to create identifiers. HealthKit still has to be on for that App ID. If Xcode cannot register it, create the App ID and profiles in Certificates, Identifiers & Profiles.
4. TestFlight does not need a separate watchOS platform on the existing iPhone listing. The watch app ships inside the iPhone archive. Watch screenshots in App Store Connect are for a later App Store submission, not for this TestFlight install.
5. Review notes: independent watch workout logger; HealthKit used for heart rate, energy, and saving the workout; no password stored on the watch.

The Xcode project signs with team `TYLF59NMJR`, the team used for real device builds. Do not sign this archive with `F8PFG9JGKF`.

The watch version and build number come from the same Flutter build as the iPhone app. `ios/Flutter/Watch.xcconfig` reads `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` from `Generated.xcconfig`. A pipeline build of `1.2.18` (`54`) stamps both apps with that version. The repo value `1.1.4+19` is not used for that build.

The watch talks to Supabase with the live project URL and publishable key compiled into `BackendClient.swift`. Those are the same defaults the iPhone app uses. No extra build flag is required.

## Live steps later

- No migration is required for V1 set sync. The watch uses existing `client_records`, `upsert_live_set`, and `append_workout_log`.
- Later live step, not applied: issue a separate watch session so the watch can refresh without using the phone refresh token. Files are in `supabase/unapplied/watch-session/`. Do not apply them until approved.
- Optional later: persist unilateral side values on the server. V1 keeps side values on the watch and writes the completed set's canonical reps and weight through the existing live-set fields.
- Do not apply anything to live Supabase `rivhgutksyddeckieknc` until you approve.

## History matching

The watch reads the same `client_records.data.workoutLogs` list the iPhone reads. The phone change lives in a separate draft, because it changes production iPhone recall.

- Same day id and exact exercise name win first.
- If that day has no value for a field, the newest completed value for the same exercise from any program or day fills it. Match by library exercise id first, then by exact exercise name.
- A null reps value is skipped for reps. A null weight value is skipped for weight.
- Saved weights stay canonical total pounds and display with the `lbs` label. Unit settings only convert a newly typed entry.
- A finished watch workout is written with `append_workout_log`, the same RPC the phone uses, so the phone history can show it. Live sets use `upsert_live_set` during the session.

On this test account, the current Push A and Pull A day ids differ from the previous program. Under this rule, Barbell bent-over row carries 8 reps and 450 lb, and Barbell flat bench press carries the earlier bench weights. The newest bench log saved weights and left reps empty, so the weight comes from that log and the reps come from the earlier bench log.

## Contextual tips

Tutorials must not slow a workout down.

Full-screen animated tiles are reserved for gestures that are easy to miss:
- swipe sideways to change exercises
- swipe vertically for live metrics
- one combined Digital Crown demo for reps and weight
- hold a box to recall a previous value, only when that value exists
- turn the Crown to view a paired superset exercise

Every other first-use note is a small hint above the workout. It does not cover Log Set, rest, or the current numbers. Start, resume, day picker, log set, rest, skip rest, final set, unilateral, timed, cardio, boxing, undo, edit, pause, finish, summary, offline, and synced all use that hint.

A full-screen tile never appears while rest, a timed exercise, or a boxing round is running. Two full-screen tiles never appear back to back. A tile can be dismissed immediately. The client does not have to complete the gesture. Help can replay any tutorial or hint, or reset all of them. A synced hint appears only after the backend confirms the save.

## Physical-device checklist

1. Fresh install. Open the watch app with no prior tips. Confirm a small hint says "Start your next workout." Confirm it does not cover the Start button.
2. Open Choose Workout Day. Confirm a small hint says "Choose any workout day."
3. Start a workout on the watch. Confirm the first full-screen tile is the exercise swipe. Dismiss it. Confirm the next full-screen tile does not appear immediately.
4. Tap reps or weight. Confirm one combined Crown demo covers both, not two separate tiles.
5. Start a workout on the iPhone. Confirm the phone screen looks the same, and the paired watch opens that same workout at the first unfinished exercise. With no watch paired, confirm Start Workout behaves as before.
6. Log set 1 with history. Confirm the hold tile appears only when a previous value exists. Hold the field and confirm last-workout recall.
7. Log a later set. Hold and confirm previous-set recall.
8. Finish a non-final set. Confirm rest starts, a small rest hint appears, and Skip Rest works. Confirm no full-screen tile covers the countdown, and the hint does not reset it.
9. Finish the last set. Confirm no rest, and the next unfinished exercise opens.
10. Swipe away from an unfinished exercise. Confirm it is not marked complete.
11. Run a superset. Confirm SUPER / SET, crown preview only when not editing, A to B with no rest, then rest after B except the last round. Confirm the superset Crown tile.
12. Run a unilateral exercise. Confirm First Side then Other Side, and rest only after the other side unless it is the last set. Confirm a small hint, not a full-screen tile.
13. Run a timed exercise. Start the timer. Confirm no full-screen tile appears, and the timer is never paused or reset.
14. Enter cardio distance with the crown. Confirm a small hint, not a full-screen tile.
15. Log boxing rounds. Confirm a small hint, and no tile while a round clock is running.
16. Undo a set, then reopen a completed set and edit it. Confirm those notes are small hints.
17. Swipe vertically to metrics. Confirm the vertical-swipe tile. Pause and resume. Finish early and confirm the incomplete status. Confirm pause and finish use small hints.
18. Finish a full workout. Confirm the summary hint. If sync is pending, confirm the watch says saved locally, not synced. After reconnect, confirm the synced hint.
19. Turn on airplane mode mid-workout. Log a set. Confirm it stays saved locally and later syncs once.
20. Repeat the workout. Confirm dismissed tips do not return. Replay one tutorial and one hint from Help, then Reset all tips.
21. Test 41mm, 45mm, and Ultra sizes, VoiceOver, Reduce Motion, haptics, and battery over a full session.
22. Switch from watch to iPhone mid-workout and back. Confirm sets, edits, and undos appear on the other device, the phone does not replace a field being typed, and finish on either device ends the other without a duplicate workout.
23. Have a coach edit a live set while the client logs on the watch. Confirm the newer timestamp wins and nothing is silently overwritten.
24. Change units and bar settings, including the 20 lb EZ bar. Confirm newly entered values convert, and every displayed saved weight stays canonical pounds with a matching lbs label.
25. GPS-only watch away from the phone, then cellular. Confirm the downloaded program still logs offline.
26. On the phone, confirm a weighted lift with no prescribed weight still shows a weight box. Confirm the watch does the same.
27. Start the Boxing day. Confirm 15 rounds, 150-second rounds, and 90-second breaks.
28. Log a weighted set on the watch, finish, and confirm the phone history shows the same canonical pounds. Start the new program on the watch. Confirm Barbell bent-over row recalls 8 x 450 lb and Barbell flat bench press recalls the earlier bench weights. Confirm a later log on the same day still wins over that older program.

## Audit rollout

1. Merge only after owner review. Merging does not apply `supabase/unapplied/watch-sync/apply.sql`.
2. Until that file is applied, ordinary phone and coach saves keep calling `upsert_live_set` and `append_workout_log`. The phone does not probe the new functions during ordinary live logging. Watch sharing stays off until `watch_sync_capability` succeeds, and that answer is cached. Two workouts on the same day can still share a live row, and a second finish still replaces the whole log with the same id.
3. After the owner applies the migration on staging, confirm an old app can still save a set and a workout, then apply live only with approval. A coach log started before the watch attempt, or a watch attempt started before the coach log, is copied onto the shared attempt so both sides end on the same sets.
4. Rollback is `supabase/unapplied/watch-sync/rollback.sql`. It drops only the additive watch tables and functions. It does not delete or rewrite legacy `live_set_logs` or `client_records` rows.
5. Sign-out leaves unsynced workouts on the watch, bound to that client id. They are not shown or uploaded for another account. The same client can sync them after signing back in.
5a. The phone sends a watch token only after the account is confirmed as that signed-in client. A default or still-loading role does not send a token. A confirmed coach or owner clears the watch. Once a real client role loads, that client is authorized.
6. The watch token is the phone access token. When it expires, local workouts stay until the phone reconnects. The refresh token is never copied.
7. App Store privacy: declare account-linked Fitness and User ID, used for app functionality, not tracking. Workout sets are sent to the existing account backend. Heart rate and energy stay on the watch and in Apple Health. They are not uploaded in the workout log. The iPhone tree has no PrivacyInfo.xcprivacy; the watch manifest no longer declares Health as collected data.
8. Saved weights stay canonical total pounds and display in the user's lb or kg unit. Added-to-bar and per-dumbbell settings change entry only. Confirming an unchanged edit keeps the stored pounds.
9. Carry-over prefers an exact set match first. Only when that set was never completed does the closest earlier completed set fill the suggestion. Phone and watch use the same rule.
10. `start_live_day` still inserts the day-start marker. After the staged migration it conflicts on the legacy partial unique index, because the old unique constraint is gone.

## Physical-device checklist

- Expired token, sign-out while the watch is disconnected, and account switch.
- Airplane mode, force-close, and reopen with a pending set and a pending finish.
- Two same-day workouts, a cleared field, unilateral sides, and a 15 x 150 second boxing day with 90 second breaks.
- Pounds, kilograms, added-to-bar, and per-dumbbell entry. Confirming an unchanged edit must keep the stored pounds. A 450 lb row must still display and edit.
- Phone and watch handoff, VoiceOver, Reduce Motion, wrist-down timers, GPS-only, and cellular.

## Accepted owner decision

No booking is required. A coach who starts the workout with a client may see that client's live watch sets. `watch_coach_start_unlocks_sets()` stays true. The coach who ran that session can still finish the shared log after the client finishes first, including during the two-hour delayed-finish window.

## Open decisions

1. Watch App ID team: `TYLF59NMJR`, matching the iPhone App ID.
2. HealthKit on iPhone: the phone already has HealthKit and the existing read strings. Starting a workout on a paired watch calls `startWatchApp`. A phone with no paired watch never makes that call. The first paired start may show the existing Health permission. The phone still does not write Health samples.
3. Unilateral sides: keep V1 local side tracking, or approve a later migration that stores each side on the server.
4. watchOS floor: keep watchOS 10, or raise to watchOS 11 / 26 to match current devices only.
