# ONE Fitness Apple Watch workout app — V1

Draft for owner review. Do not merge, deploy, or apply live backend changes from this note.

## Architecture

Native watchOS SwiftUI app, companion to the existing Flutter iPhone app.

- Shared workout rules live in `ios/ONEFitnessWorkoutKit` and mirror the iPhone logger: set completion, rest parsing, supersets, canonical pounds, last-performance recall, and newest-timestamp live-set merge.
- The watch talks to the existing Supabase project with the signed-in user's access token. It never stores a password. The iPhone sends the current session over Watch Connectivity after sign-in.
- Sets save locally first, then queue `upsert_live_set`. Offline edits stay pending until the network returns.
- HealthKit runs a strength-training workout session for heart rate, elapsed time, and estimated calories. Watch Connectivity carries workout identity and auth. HealthKit mirroring is started when the OS supports it.
- iPhone Start Workout sends the same attempt id to the paired watch. Phone logging is unchanged when no watch is present.

## Minimum versions

- Watch: watchOS 10 or later. Series 6 and later, SE (2nd generation) and later, and Ultra models are the practical install base in 2026. Series 4, Series 5, and SE (1st generation) stop at watchOS 10.
- iPhone companion: existing iOS 15 deployment target is unchanged. Watch Connectivity works on that target. Workout mirroring needs iOS 17 or later.
- Independent watch use: cellular or Wi-Fi, plus a previously downloaded program.

## Owner prerequisites

1. Apple Developer App ID `com.onefitness.onefitness.watchkitapp` under the same team used for `com.onefitness.onefitness`.
2. Enable HealthKit on the watch App ID. Enable Watch Connectivity on both App IDs.
3. Provisioning profiles for the watch app and an updated iPhone profile that can embed it.
4. App Store Connect: add the watchOS app to the existing iPhone listing. Do not submit until you approve.
5. Review notes: independent watch workout logger; HealthKit used for heart rate, energy, and saving the workout; no password stored on the watch.

The Xcode project currently signs with team `F8PFG9JGKF`. The standing instruction named team `TYLF59NMJR`. Confirm which team should own the new watch App ID before the first device build.

## Live steps later

- No migration is required for V1. The watch uses existing `client_records`, `upsert_live_set`, `start_live_day`, and `append_workout_log`.
- Optional later: persist unilateral side values on the server. V1 keeps side values on the watch and writes the completed set's canonical reps and weight through the existing live-set fields.
- Do not apply anything to live Supabase `rivhgutksyddeckieknc` until you approve.

## History matching

The watch reads the same `client_records.data.workoutLogs` list the iPhone reads.

- A row that stayed on the day uses the phone `getLastSetData` rule: exact exercise name, same day id, completed set, newest log first. It does not match by prescription id. A previous program whose day id changed does not fill that row.
- A swapped-in row uses the phone `lastTimeFor` rule: library exercise id first, otherwise the same name ignoring capitals and extra spaces, across every program and day.
- Saved weights stay canonical total pounds and display with the `lbs` label. Unit settings only convert a newly typed entry.
- A finished watch workout is written with `append_workout_log`, the same RPC the phone uses, so the phone history can show it. Live sets use `upsert_live_set` during the session.

## Contextual tips

First-use tips appear only when the matching action is first relevant. They never log a set, change an input, or pause rest, boxing, or a timed clock. Dismissed tips stay dismissed. Help can replay one tip or reset all of them. A synced tip appears only after the backend confirms the save.

## Physical-device checklist

1. Fresh install. Open the watch app with no prior tips. Confirm the home tip says "Start your next workout."
2. Open Choose Workout Day. Confirm "Choose any workout day."
3. Start a workout on the watch. Confirm swipe, crown, hold, and Log Set tips appear one at a time.
4. Start a workout on iPhone. Confirm the paired watch opens the same attempt and Resume appears if you leave and return.
5. Log set 1 with history. Hold the field and confirm last-workout recall. Confirm the hold tip appears only when a value exists.
6. Log a later set. Hold and confirm previous-set recall.
7. Finish a non-final set. Confirm rest starts, the rest tip appears, and Skip Rest works. Confirm the tip does not reset the countdown.
8. Finish the last set. Confirm no rest, and the next unfinished exercise opens.
9. Swipe away from an unfinished exercise. Confirm it is not marked complete.
10. Run a superset. Confirm SUPER / SET, crown preview only when not editing, A to B with no rest, then rest after B except the last round.
11. Run a unilateral exercise. Confirm First Side then Other Side, and rest only after the other side unless it is the last set.
12. Run a timed exercise. Start the timer. Confirm a tip never pauses or resets it.
13. Enter cardio distance with the crown.
14. Log boxing rounds.
15. Undo a set, then reopen a completed set and edit it.
16. Swipe vertically to metrics. Pause and resume. Finish early and confirm the incomplete status.
17. Finish a full workout. Confirm the summary. If sync is pending, confirm the watch says saved locally, not synced. After reconnect, confirm the synced tip.
18. Turn on airplane mode mid-workout. Log a set. Confirm it stays saved locally and later syncs once.
19. Repeat the workout. Confirm dismissed tips do not return. Replay one tip from Help, then Reset all tips.
20. Test 41mm, 45mm, and Ultra sizes, VoiceOver, Reduce Motion, haptics, and battery over a full session.
21. Switch from watch to iPhone mid-workout and back. Confirm no duplicate sets or workouts.
22. Have a coach edit a live set while the client logs on the watch. Confirm the newer timestamp wins and nothing is silently overwritten.
23. Change units and bar settings, including the 20 lb EZ bar. Confirm newly entered values convert, and every displayed saved weight stays canonical pounds with a matching lbs label.
24. GPS-only watch away from the phone, then cellular. Confirm the downloaded program still logs offline.

## Open decisions

1. Watch App ID team: keep `F8PFG9JGKF` to match the current Xcode project, or switch both apps to `TYLF59NMJR`.
2. HealthKit on iPhone: keep the current read-only Health strings, or add a later iPhone write path for mirrored workouts.
3. Unilateral sides: keep V1 local side tracking, or approve a later migration that stores each side on the server.
4. watchOS floor: keep watchOS 10, or raise to watchOS 11 / 26 to match current devices only.
