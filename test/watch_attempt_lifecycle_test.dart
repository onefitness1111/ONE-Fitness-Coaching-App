import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/live_log/live_log_sync.dart";
import "package:onefitness/core/watch/watch_attempt_lifecycle.dart";
import "package:onefitness/core/watch/watch_sync_capability.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LiveLogOutbox.resetForTest();
    LiveLogOutbox.debugUserId = "client-a";
    WatchSyncCapability.resetForTest();
  });

  tearDown(() {
    LiveLogOutbox.resetForTest();
    LiveLogOutbox.pendingAttemptStart = null;
  });

  test("first set pins locally, start runs once, finish waits, discard ends that id", () async {
    final calls = <String>[];
    final life = WatchAttemptLifecycle(
      startAttempt: (id) async {
        calls.add("watch_start_attempt:$id");
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return "canonical-a";
      },
      endAttempt: (id) async => calls.add("watch_end_attempt:$id"),
    );

    life.pinLocal("local-a");
    final first = life.ensureStarted("local-a");
    final second = life.ensureStarted("local-a");
    expect(identical(first, second), isTrue);
    await life.beforeFinish();
    expect(calls, ["watch_start_attempt:local-a"]);
    expect(life.pinnedId, "canonical-a");
    await life.discard();
    expect(calls.last, "watch_end_attempt:canonical-a");
  });

  test("two rapid edits keep the later value because setField stamps at call time", () {
    final live = LiveLogController(
      clientId: "client-a",
      date: "2026-12-30",
      dayId: "push",
      programId: "p",
      myName: "Client",
      myRole: "client",
    );
    live.setField("Bench", 1, "reps", 8);
    live.setField("Bench", 1, "reps", 9);
    expect(live.sets[LiveLogController.key("Bench", 1)]!.reps, 9);
    live.dispose();
  });

  test("a no-watch edit queues synchronously without an attempt id", () async {
    final calls = <String>[];
    LiveLogOutbox.debugSend = (op) async {
      calls.add((op["attempt"] ?? "").toString().isEmpty ? "upsert_live_set" : "watch_upsert_own_set");
    };
    final live = LiveLogController(
      clientId: "client-a",
      date: "2026-12-30",
      dayId: "push",
      programId: "p",
      myName: "Client",
      myRole: "client",
    );
    live.setField("Bench", 1, "reps", 8);
    expect(live.sets[LiveLogController.key("Bench", 1)]!.reps, 8);
    expect(live.sharedAttempt, isEmpty);
    live.dispose();
  });

  test("a late start from the previous day does not pin the next day", () async {
    final started = <String>[];
    final life = WatchAttemptLifecycle(
      startAttempt: (id) async {
        started.add(id);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return "canonical-$id";
      },
      endAttempt: (_) async {},
    );
    life.bind("day-1", "att-1");
    final first = life.ensureStarted("att-1");
    life.bind("day-2", "att-2");
    await first;
    expect(life.pinnedId, isEmpty);
    expect(life.dayId, "day-2");
    await life.ensureStarted("att-2");
    expect(life.pinnedId, "canonical-att-2");
    expect(started, ["att-1", "att-2"]);
  });

  test("bind then open returns the watch attempt for discard, finish, and edits", () async {
    final ended = <String>[];
    final life = WatchAttemptLifecycle(
      startAttempt: (id) async => id,
      endAttempt: (id) async => ended.add(id),
    );
    life.bind("day-1", "phone-attempt");
    final opened = life.attemptIdForDay(sharedAttempt: "watch-attempt", localAttempt: "phone-attempt");
    expect(opened, "watch-attempt");
    await life.discard(fallbackAttemptId: opened);
    expect(ended, ["watch-attempt"]);
  });

  test("an unresolved watch op stays queued until capability is confirmed", () async {
    final calls = <String>[];
    LiveLogOutbox.debugCapability = () async => false;
    LiveLogOutbox.debugSend = (op) async {
      calls.add((op["attempt"] ?? "").toString().isEmpty ? "legacy" : "watch");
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
      "awaitCapability": true,
    });
    for (var i = 0; i < 20 && calls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    expect(calls, ["legacy"]);
  });

  test("unknown capability is not confirmed off", () {
    expect(WatchSyncCapability.confirmedOff, isFalse);
    expect(WatchSyncCapability.unknown, isFalse);
  });
}
