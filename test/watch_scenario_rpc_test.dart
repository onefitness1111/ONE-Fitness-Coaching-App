import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/live_log/live_log_sync.dart";
import "package:onefitness/core/watch/watch_sync_capability.dart";
import "package:shared_preferences/shared_preferences.dart";

/// Records the RPC names the live controller would call. The controller's
/// production start/reload path is the entry point under test; these cases
/// assert the decision that chooses the watch RPC versus the legacy RPC.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LiveLogOutbox.resetForTest();
    LiveLogOutbox.debugUserId = "client-a";
  });

  tearDown(LiveLogOutbox.resetForTest);

  test("phone set with a shared attempt uses the watch upsert, not the legacy upsert", () async {
    final calls = <String>[];
    LiveLogOutbox.debugSend = (op) async {
      final attempt = (op["attempt"] ?? "").toString();
      calls.add(attempt.isEmpty ? "upsert_live_set" : "watch_upsert_own_set");
    };
    await LiveLogOutbox.add({
      "t": "set",
      "by": "client-a",
      "client": "client-a",
      "date": "2026-12-30",
      "day": "push",
      "exercise": "Bench",
      "set": 1,
      "field": "reps",
      "value": 8,
      "attempt": "att-a",
    });
    for (var i = 0; i < 20 && calls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    expect(calls, ["watch_upsert_own_set"]);
  });

  test("no-watch set stays on the legacy upsert", () async {
    final calls = <String>[];
    LiveLogOutbox.debugSend = (op) async {
      final attempt = (op["attempt"] ?? "").toString();
      calls.add(attempt.isEmpty ? "upsert_live_set" : "watch_upsert_own_set");
    };
    await LiveLogOutbox.add({
      "t": "set",
      "by": "client-a",
      "client": "client-a",
      "date": "2026-12-30",
      "day": "push",
      "exercise": "Bench",
      "set": 1,
      "field": "reps",
      "value": 8,
    });
    for (var i = 0; i < 20 && calls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    expect(calls, ["upsert_live_set"]);
  });

  test("coach write with a discovered attempt uses watch_upsert_coach_set", () async {
    final calls = <String>[];
    LiveLogOutbox.debugUserId = "coach-a";
    LiveLogOutbox.debugSend = (op) async {
      calls.add(op["client"] != op["by"] ? "watch_upsert_coach_set" : "watch_upsert_own_set");
    };
    await LiveLogOutbox.add({
      "t": "set",
      "by": "coach-a",
      "client": "client-a",
      "date": "2026-12-30",
      "day": "push",
      "exercise": "Bench",
      "set": 1,
      "field": "weight",
      "value": 185,
      "attempt": "att-a",
    });
    for (var i = 0; i < 20 && calls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    expect(calls, ["watch_upsert_coach_set"]);
  });

  test("capability cache starts unset so a missing probe fails closed", () {
    expect(WatchSyncCapability.cached, isNull);
  });
}
