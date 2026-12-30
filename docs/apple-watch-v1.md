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

## Open decisions

1. Watch App ID team: keep `F8PFG9JGKF` to match the current Xcode project, or switch both apps to `TYLF59NMJR`.
2. HealthKit on iPhone: keep the current read-only Health strings, or add a later iPhone write path for mirrored workouts.
3. Unilateral sides: keep V1 local side tracking, or approve a later migration that stores each side on the server.
4. watchOS floor: keep watchOS 10, or raise to watchOS 11 / 26 to match current devices only.
