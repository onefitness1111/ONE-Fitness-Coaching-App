import "dart:convert";
import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/live_log/live_log_sync.dart";
import "package:onefitness/core/watch/watch_log_merge.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:supabase_flutter/supabase_flutter.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LiveLogOutbox.resetForTest();
    LiveLogOutbox.debugUserId = "client-a";
    LiveLogOutbox.debugRetryDelay = const Duration(days: 1);
  });

  tearDown(LiveLogOutbox.resetForTest);

  LiveLogController controller({
    String clientId = "client-a",
    String date = "2026-12-30",
    String dayId = "push",
    String programId = "prog",
    String attemptId = "att-a",
  }) =>
      LiveLogController(
        clientId: clientId,
        date: date,
        dayId: dayId,
        programId: programId,
        myName: "A",
        myRole: "client",
        attemptId: attemptId,
      );

  Map<String, dynamic> rowFromVector(Map<String, dynamic> raw) {
    final cleared = ((raw["clearedFields"] as List?) ?? const []).map((e) => e.toString()).toSet();
    return {
      "attempt_id": "att-a",
      "exercise_name": "Bench",
      "set_num": 1,
      "reps": cleared.contains("completedReps") ? null : raw["completedReps"],
      "weight": cleared.contains("completedWeight") ? null : raw["completedWeight"],
      "time_text": cleared.contains("completedTime") ? null : raw["completedTime"],
      "distance_text": cleared.contains("completedDistance") ? null : raw["completedDistance"],
      "reps_at": raw["repsAt"] ?? raw["setLoggedAt"],
      "weight_at": raw["weightAt"] ?? raw["setLoggedAt"],
      "time_at": raw["timeAt"] ?? raw["setLoggedAt"],
      "distance_at": raw["distanceAt"] ?? raw["setLoggedAt"],
      "reps_cleared": cleared.contains("completedReps"),
      "weight_cleared": cleared.contains("completedWeight"),
      "time_cleared": cleared.contains("completedTime"),
      "distance_cleared": cleared.contains("completedDistance"),
    };
  }

  test("live controller applies the stored row and a conflict result", () async {
    final live = controller();
    live.sharedAttempt = "att-a";
    LiveLogOutbox.addAuthoritativeListener(live.applyAuthoritative);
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
      "program": "prog",
      "exercise": "Bench",
      "set": 1,
      "field": "weight",
      "value": 40,
      "at": "2026-12-30T12:00:00Z",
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

  test("merge vectors apply older then newer through the live controller", () {
    final raw = File("test/watch_merge_vectors.json").readAsStringSync();
    final root = decodeMergeVectors(raw);
    final cases = (root["cases"] as List).cast<Map<String, dynamic>>();
    expect(cases, hasLength(9));
    for (final item in cases) {
      final live = controller();
      live.sharedAttempt = "att-a";
      live.applyRemoteRow(rowFromVector(Map<String, dynamic>.from(item["older"] as Map)));
      live.applyRemoteRow(rowFromVector(Map<String, dynamic>.from(item["newer"] as Map)));
      final expectMap = Map<String, dynamic>.from(item["expect"] as Map);
      final value = live.sets[LiveLogController.key("Bench", 1)];
      if (expectMap.containsKey("completedReps")) {
        expect(value?.reps, expectMap["completedReps"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("completedWeight")) {
        expect(value?.weight, expectMap["completedWeight"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("completedTime")) {
        expect(value?.time, expectMap["completedTime"], reason: item["name"] as String);
      }
    }
  });

  test("a newer unsynced local edit survives an older in-flight server row", () {
    final live = controller();
    live.sharedAttempt = "att-a";
    live.sets[LiveLogController.key("Bench", 1)] = LiveSetValue()
      ..reps = 8
      ..repsAt = DateTime.parse("2026-12-30T12:00:00Z").toUtc()
      ..weight = 40
      ..weightAt = DateTime.parse("2026-12-30T12:00:00Z").toUtc();
    live.setField("Bench", 1, "reps", 10);
    live.applyAuthoritative({
      "applied": true,
      "attempt_id": "att-a",
      "exercise_name": "Bench",
      "set_num": 1,
      "reps": 8,
      "weight": 40,
      "reps_at": "2026-12-30T12:00:00Z",
      "weight_at": "2026-12-30T12:00:00Z",
    }, {
      "client": "client-a",
      "date": "2026-12-30",
      "day": "push",
      "program": "prog",
      "exercise": "Bench",
      "set": 1,
      "field": "reps",
      "value": 8,
      "at": "2026-12-30T12:00:00Z",
      "attempt": "att-a",
    });
    final value = live.sets[LiveLogController.key("Bench", 1)];
    expect(value?.reps, 10);
    expect(value?.weight, 40);
  });

  test("an authoritative row for another day does not mutate this controller", () {
    final live = controller();
    live.sharedAttempt = "att-a";
    live.applyAuthoritative({
      "attempt_id": "att-a",
      "exercise_name": "Bench",
      "set_num": 1,
      "reps": 3,
      "reps_at": "2026-12-30T12:00:00Z",
    }, {
      "client": "client-a",
      "date": "2026-12-29",
      "day": "push",
      "program": "prog",
      "exercise": "Bench",
      "set": 1,
      "attempt": "att-a",
    });
    expect(live.sets[LiveLogController.key("Bench", 1)], isNull);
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

  test("held watch ops retry only after a successful capability check", () async {
    final sent = <int>[];
    LiveLogOutbox.debugCapability = () async => false;
    LiveLogOutbox.debugSend = (op) async {
      sent.add((op["value"] as num).toInt());
    };
    SharedPreferences.setMockInitialValues({
      "live_log_outbox_v1": jsonEncode([
        {
          "t": "set",
          "by": "client-a",
          "client": "client-a",
          "date": "2026-12-30",
          "day": "push",
          "program": "prog",
          "exercise": "Bench",
          "set": 1,
          "field": "reps",
          "value": 8,
          "held": true,
          "attempt": "att-a",
          "opId": "held-1",
          "revision": 4,
        },
      ]),
    });
    LiveLogOutbox.resetForTest();
    LiveLogOutbox.debugUserId = "client-a";
    LiveLogOutbox.debugCapability = () async => false;
    LiveLogOutbox.debugSend = (op) async {
      sent.add((op["value"] as num).toInt());
    };
    await LiveLogOutbox.flush();
    expect(sent, isEmpty);
    expect(LiveLogOutbox.heldCount, 1);
    LiveLogOutbox.debugCapability = () async => true;
    await LiveLogOutbox.retryHeldAfterCapability();
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    expect(sent, [8]);
    expect(LiveLogOutbox.heldCount, 0);
  });

  test("a no-watch 42501 does not enter watch held state", () async {
    var calls = 0;
    LiveLogOutbox.debugCapability = () async => true;
    LiveLogOutbox.debugSend = (op) async {
      calls++;
      throw PostgrestException(message: "permission denied", code: "42501");
    };
    await LiveLogOutbox.add({
      "t": "set",
      "by": "client-a",
      "client": "client-a",
      "date": "2026-12-30",
      "day": "push",
      "exercise": "Squat",
      "set": 1,
      "field": "reps",
      "value": 5,
    });
    for (var i = 0; i < 15; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    expect(calls, 1);
    expect(LiveLogOutbox.heldCount, 0);
    final raw = (await SharedPreferences.getInstance()).getString("live_log_outbox_v1");
    final queued = raw == null ? <Map>[] : (jsonDecode(raw) as List).cast<Map>();
    expect(queued, isEmpty);
  });

  test("canonical alias rewrites queued ops and still applies the stored row", () async {
    final live = controller(attemptId: "offline-1");
    live.sharedAttempt = "offline-1";
    LiveLogOutbox.debugSend = (op) async {
      LiveLogOutbox.lastAuthoritative = {
        "attempt_id": "canonical-2",
        "exercise_name": "Bench",
        "set_num": 1,
        "reps": 8,
        "reps_at": "2026-12-30T12:00:00Z",
        "applied": true,
      };
    };
    LiveLogOutbox.addAuthoritativeListener(live.applyAuthoritative);
    await LiveLogOutbox.add({
      "t": "set",
      "by": "client-a",
      "client": "client-a",
      "date": "2026-12-30",
      "day": "push",
      "program": "prog",
      "exercise": "Bench",
      "set": 1,
      "field": "reps",
      "value": 8,
      "at": "2026-12-30T12:00:00Z",
      "attempt": "offline-1",
    });
    await LiveLogOutbox.add({
      "t": "set",
      "by": "client-a",
      "client": "client-a",
      "date": "2026-12-30",
      "day": "push",
      "program": "prog",
      "exercise": "Bench",
      "set": 1,
      "field": "weight",
      "value": 40,
      "at": "2026-12-30T12:00:01Z",
      "attempt": "offline-1",
    });
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
      if (LiveLogOutbox.pendingCount == 0) break;
    }
    final raw = (await SharedPreferences.getInstance()).getString("live_log_outbox_v1");
    final queued = raw == null ? <Map>[] : (jsonDecode(raw) as List).cast<Map>();
    expect(queued.every((op) => op["attempt"] == "canonical-2" || queued.isEmpty), true);
    expect(live.sharedAttempt, "canonical-2");
    live.applyAuthoritative(
      {
        "attempt_id": "canonical-2",
        "exercise_name": "Bench",
        "set_num": 1,
        "weight": 40,
        "weight_at": "2026-12-30T12:00:01Z",
        "applied": true,
      },
      {
        "client": "client-a",
        "date": "2026-12-30",
        "day": "push",
        "program": "prog",
        "exercise": "Bench",
        "set": 1,
        "field": "weight",
        "attempt": "offline-1",
        "at": "2026-12-30T12:00:01Z",
      },
    );
    expect(live.sets[LiveLogController.key("Bench", 1)]?.weight, 40);
  });

  test("retrying a held op does not replace a newer edit of the same field", () async {
    LiveLogOutbox.debugCapability = () async => true;
    SharedPreferences.setMockInitialValues({
      "live_log_outbox_v1": jsonEncode([
        {
          "t": "set",
          "by": "client-a",
          "client": "client-a",
          "date": "2026-12-30",
          "day": "push",
          "exercise": "Bench",
          "set": 1,
          "field": "reps",
          "value": 8,
          "at": "2026-12-30T12:00:00Z",
          "attempt": "att-a",
          "held": true,
          "opId": "held-1",
          "revision": 1,
        },
        {
          "t": "set",
          "by": "client-a",
          "client": "client-a",
          "date": "2026-12-30",
          "day": "push",
          "exercise": "Bench",
          "set": 1,
          "field": "reps",
          "value": 12,
          "at": "2026-12-30T12:01:00Z",
          "attempt": "att-a",
          "opId": "newer-2",
          "revision": 2,
        },
      ]),
    });
    LiveLogOutbox.resetForTest();
    LiveLogOutbox.debugUserId = "client-a";
    LiveLogOutbox.debugRetryDelay = const Duration(days: 1);
    LiveLogOutbox.debugCapability = () async => true;
    final sent = <int>[];
    LiveLogOutbox.debugSend = (op) async {
      sent.add((op["value"] as num).toInt());
    };
    await LiveLogOutbox.retryHeldAfterCapability();
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    expect(sent, [12]);
  });

  test("an older stored row does not rewind a newer remote field", () {
    final live = controller();
    live.applyRemoteRow({
      "exercise_name": "Bench",
      "set_num": 1,
      "weight": 50,
      "weight_at": "2026-12-30T12:02:00Z",
      "attempt_id": "att-a",
    });
    live.applyAuthoritative(
      {
        "attempt_id": "att-a",
        "exercise_name": "Bench",
        "set_num": 1,
        "reps": 8,
        "reps_at": "2026-12-30T12:00:00Z",
        "weight": 40,
        "weight_at": "2026-12-30T12:00:00Z",
        "applied": true,
      },
      {
        "client": "client-a",
        "date": "2026-12-30",
        "day": "push",
        "program": "prog",
        "exercise": "Bench",
        "set": 1,
        "field": "reps",
        "attempt": "att-a",
        "at": "2026-12-30T12:00:00Z",
      },
    );
    expect(live.sets[LiveLogController.key("Bench", 1)]?.weight, 50);
  });

  test("revision does not restart after the queue drains", () async {
    LiveLogOutbox.debugSend = (op) async {};
    await LiveLogOutbox.add({
      "t": "set",
      "by": "client-a",
      "client": "client-a",
      "date": "2026-12-30",
      "day": "push",
      "program": "prog",
      "exercise": "Bench",
      "set": 1,
      "field": "reps",
      "value": 8,
      "attempt": "att-a",
    });
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    await LiveLogOutbox.add({
      "t": "set",
      "by": "client-a",
      "client": "client-a",
      "date": "2026-12-30",
      "day": "push",
      "program": "prog",
      "exercise": "Bench",
      "set": 1,
      "field": "reps",
      "value": 9,
      "attempt": "att-a",
    });
    final raw = (await SharedPreferences.getInstance()).getString("live_log_outbox_v1");
    final queued = (jsonDecode(raw!) as List).cast<Map>();
    expect(queued.single["revision"], 2);
  });
}
