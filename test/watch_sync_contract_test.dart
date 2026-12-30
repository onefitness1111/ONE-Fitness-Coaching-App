import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/watch/watch_sync_requests.dart";
import "package:onefitness/core/watch/watch_sync_capability.dart";

void main() {
  test("phone watch writes use the watch RPC and legacy writes stay legacy", () {
    final watch = WatchSyncRequests.watchSetParams({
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
    });
    expect(watch["p_cleared"], true);
    expect(watch["p_attempt"], "attempt-a");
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

  test("only a missing function is a definitive capability miss", () {
    expect(WatchSyncRequests.missingCapability(code: "PGRST202", message: ""), true);
    expect(WatchSyncRequests.missingCapability(code: "42703", message: "column does not exist"), false);
    expect(WatchSyncCapability.cached, isNull);
  });
}
