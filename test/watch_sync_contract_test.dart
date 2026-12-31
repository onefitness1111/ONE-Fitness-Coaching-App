import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/watch/watch_sync_requests.dart";
import "package:onefitness/core/watch/watch_sync_capability.dart";

void main() {
  test("phone watch writes use the watch RPC and legacy writes stay legacy", () {
    final own = WatchSyncRequests.watchSetParams({
      "client": "c",
      "date": "2026-12-30",
      "day": "push",
      "program": "prog",
      "exercise": "Bench",
      "set": 1,
      "field": "weight",
      "value": null,
      "attempt": "attempt-a",
      "at": "2026-12-30T12:00:00Z",
    }, coachWrite: false);
    expect(WatchSyncRequests.watchSetRpc(coachWrite: false), "watch_upsert_own_set");
    expect(own.containsKey("p_client"), false);
    expect(own["p_cleared"], true);
    expect(own["p_attempt"], "attempt-a");
    final coach = WatchSyncRequests.watchSetParams({
      "client": "c",
      "date": "2026-12-30",
      "day": "push",
      "program": "prog",
      "exercise": "Bench",
      "set": 1,
      "field": "reps",
      "value": 8,
      "attempt": "attempt-a",
      "at": "2026-12-30T12:00:00Z",
    }, coachWrite: true);
    expect(WatchSyncRequests.watchSetRpc(coachWrite: true), "watch_upsert_coach_set");
    expect(coach["p_client"], "c");
    final legacy = WatchSyncRequests.legacySetParams({
      "client": "c",
      "date": "2026-12-30",
      "day": "push",
      "program": "prog",
      "exercise": "Bench",
      "set": 1,
      "field": "reps",
      "value": 8,
      "at": "2026-12-30T12:00:00Z",
    });
    expect(legacy.containsKey("p_cleared"), false);
    expect(legacy.containsKey("p_attempt"), false);
    expect(WatchSyncRequests.legacyLiveColumns.contains("time_text"), false);
  });

  test("watch-shared PostgREST authorization and retry codes follow section 9", () {
    // Captured from local PostgREST: HTTP 400
    // {"code":"P0001","details":null,"hint":null,"message":"Not allowed."}
    expect(
      WatchSyncRequests.watchSharedAuthRejected(code: "P0001", message: "Not allowed."),
      true,
    );
    expect(WatchSyncRequests.watchSharedTransient(code: "429", message: "Too Many Requests"), true);
    expect(WatchSyncRequests.watchSharedTransient(code: "500", message: "upstream"), true);
    expect(WatchSyncRequests.watchSharedTransient(code: "XX000", message: "internal"), true);
    expect(WatchSyncRequests.watchSharedTransient(code: "57014", message: "canceling statement"), true);
    expect(WatchSyncRequests.watchSharedTransient(code: "53300", message: "too many connections"), true);
    expect(WatchSyncRequests.watchSharedTransient(code: "PGRST001", message: "could not connect"), true);
    expect(WatchSyncRequests.watchSharedTransient(code: "P0001", message: "Not allowed."), false);
    expect(WatchSyncRequests.watchSharedAuthRetry(code: "PGRST301", message: "JWT expired"), true);
    expect(WatchSyncRequests.watchSharedAuthRetry(code: "PGRST303", message: "JWT expired"), true);
    expect(WatchSyncRequests.watchSharedAuthRetry(code: "401", message: "Unauthorized"), true);
    expect(
      WatchSyncRequests.watchSharedAuthRejected(code: "42501", message: "permission denied"),
      true,
    );
  });

  test("unilateral timed sets send p_text and a start response adopts the canonical attempt", () {
    final timed = WatchSyncRequests.watchSetParams({
      "date": "2026-12-30",
      "day": "push",
      "program": "prog",
      "exercise": "Split squat",
      "set": 1,
      "field": "firstSideTime",
      "value": null,
      "text": "00:40",
      "attempt": "attempt-a",
      "at": "2026-12-30T12:00:00Z",
    }, coachWrite: false);
    expect(timed["p_text"], "00:40");
    expect(timed.containsKey("p_client"), false);
    expect(
      WatchSyncRequests.canonicalAttemptId({"attempt_id": "canonical-a", "applied": true}),
      "canonical-a",
    );
    final start = WatchSyncRequests.startAttemptParams(
      clientId: "client",
      date: "2026-12-30",
      dayId: "push",
      programId: "prog",
      attemptId: "attempt-a",
    );
    expect(start["p_attempt_id"], "attempt-a");
  });

  test("only a missing function is a definitive capability miss", () {
    expect(WatchSyncRequests.missingCapability(code: "PGRST202", message: ""), true);
    expect(WatchSyncRequests.missingCapability(code: "42703", message: "column does not exist"), false);
    expect(WatchSyncCapability.cached, isNull);
  });
}
