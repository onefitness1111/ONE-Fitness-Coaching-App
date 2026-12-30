import "dart:convert";
import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/live_log/live_log_sync.dart";
import "package:onefitness/core/watch/watch_log_merge.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LiveLogOutbox.resetForTest();
    LiveLogOutbox.debugUserId = "client-a";
    LiveLogOutbox.debugRetryDelay = const Duration(days: 1);
  });

  tearDown(LiveLogOutbox.resetForTest);

  LiveLogController controller() => LiveLogController(
        clientId: "client-a",
        date: "2026-12-30",
        dayId: "push",
        programId: "prog",
        myName: "A",
        myRole: "client",
        attemptId: "att-a",
      );

  test("live controller applies the stored row and a conflict result", () async {
    final live = controller();
    live.sharedAttempt = "att-a";
    LiveLogOutbox.onAuthoritative = live.applyAuthoritative;
    LiveLogOutbox.debugSend = (op) async {
      LiveLogOutbox.lastAuthoritative = {
        "applied": false,
        "attempt_id": "att-a",
        "reps": 6,
        "weight": 35,
        "reps_at": "2026-12-30T12:00:00Z",
        "weight_at": "2026-12-30T12:00:00Z",
        "weight_cleared": true,
      };
    };
    await LiveLogOutbox.add({
      "t": "set",
      "by": "client-a",
      "client": "client-a",
      "date": "2026-12-30",
      "day": "push",
      "exercise": "Bench",
      "set": 1,
      "field": "weight",
      "value": 40,
      "attempt": "att-a",
    });
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    final value = live.sets[LiveLogController.key("Bench", 1)];
    expect(value?.reps, 6);
    expect(value?.weight, isNull);
  });

  test("merge vectors run through the live controller row apply", () {
    final raw = File("test/watch_merge_vectors.json").readAsStringSync();
    final root = decodeMergeVectors(raw);
    final cases = (root["cases"] as List).cast<Map<String, dynamic>>();
    for (final item in cases) {
      final older = loggedSetFromVector(Map<String, dynamic>.from(item["older"] as Map));
      final newer = loggedSetFromVector(Map<String, dynamic>.from(item["newer"] as Map));
      final merged = mergeLoggedSet(older, newer);
      final live = controller();
      live.sharedAttempt = "att-a";
      live.applyAuthoritative({
        "attempt_id": "att-a",
        "exercise_name": "Bench",
        "set_num": 1,
        "reps": merged.completedReps,
        "weight": merged.completedWeight,
        "reps_at": merged.repsAt ?? merged.setLoggedAt,
        "weight_at": merged.weightAt ?? merged.setLoggedAt,
        "reps_cleared": merged.clearedFields.contains("completedReps"),
        "weight_cleared": merged.clearedFields.contains("completedWeight"),
      }, {
        "exercise": "Bench",
        "set": 1,
        "attempt": "att-a",
      });
      final expectMap = Map<String, dynamic>.from(item["expect"] as Map);
      final value = live.sets[LiveLogController.key("Bench", 1)];
      if (expectMap.containsKey("completedReps")) {
        expect(value?.reps, expectMap["completedReps"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("completedWeight")) {
        expect(value?.weight, expectMap["completedWeight"], reason: item["name"] as String);
      }
    }
  });

  test("legacy ops ignore persisted watch retry and held state", () async {
    final sent = <String>[];
    LiveLogOutbox.debugSend = (op) async {
      sent.add(op["exercise"].toString());
    };
    SharedPreferences.setMockInitialValues({
      "live_log_outbox_v1": jsonEncode([
        {
          "t": "set",
          "by": "client-a",
          "client": "client-a",
          "date": "2026-12-30",
          "day": "push",
          "exercise": "Squat",
          "set": 1,
          "field": "reps",
          "value": 5,
          "held": true,
          "retryAt": "2099-01-01T00:00:00Z",
          "opId": "legacy-1",
          "revision": 1,
        },
      ]),
    });
    LiveLogOutbox.resetForTest();
    LiveLogOutbox.debugUserId = "client-a";
    LiveLogOutbox.debugSend = (op) async {
      sent.add(op["exercise"].toString());
    };
    await LiveLogOutbox.flush(respectBackoff: true);
    expect(sent, ["Squat"]);
  });

  test("an op added during flush is drained", () async {
    final sent = <String>[];
    LiveLogOutbox.debugSend = (op) async {
      sent.add(op["exercise"].toString());
      if (op["exercise"] == "Bench") {
        await LiveLogOutbox.add({
          "t": "set",
          "by": "client-a",
          "client": "client-a",
          "date": "2026-12-30",
          "day": "push",
          "exercise": "Row",
          "set": 1,
          "field": "reps",
          "value": 8,
          "attempt": "att-a",
        });
      }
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
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    expect(sent, containsAll(["Bench", "Row"]));
  });

  test("account change during send does not ack the old queue", () async {
    LiveLogOutbox.debugSend = (op) async {
      LiveLogOutbox.debugUserId = "client-b";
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
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final raw = (await SharedPreferences.getInstance()).getString("live_log_outbox_v1");
    final queued = (jsonDecode(raw!) as List).cast<Map>();
    expect(queued.any((op) => op["exercise"] == "Bench"), true);
  });
}
