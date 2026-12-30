import "dart:convert";

import "package:flutter_test/flutter_test.dart";
import "package:http/http.dart" as http;
import "package:http/testing.dart";
import "package:onefitness/core/live_log/live_log_sync.dart";
import "package:onefitness/core/watch/watch_sync_requests.dart";
import "package:postgrest/postgrest.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LiveLogOutbox.resetForTest();
    LiveLogOutbox.debugUserId = "client-a";
    LiveLogOutbox.debugRetryDelay = Duration.zero;
  });

  tearDown(LiveLogOutbox.resetForTest);

  Future<List<Map>> queuedOps() async {
    // add() starts flush without awaiting it.
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await LiveLogOutbox.flush();
    }
    final raw = (await SharedPreferences.getInstance()).getString("live_log_outbox_v1");
    if (raw == null || raw.isEmpty) return [];
    return (jsonDecode(raw) as List).cast<Map>();
  }

  Future<PostgrestException> rpcError({
    required int status,
    required String code,
    required String message,
  }) async {
    final client = PostgrestClient(
      "http://postgrest.test",
      httpClient: MockClient((request) async {
        return http.Response(
          jsonEncode({
            "code": code,
            "details": null,
            "hint": null,
            "message": message,
          }),
          status,
          headers: {"content-type": "application/json"},
          request: request,
        );
      }),
      retryEnabled: false,
    );
    try {
      await client.rpc("watch_upsert_own_set", params: {"p_attempt": "att-a"});
      fail("expected PostgrestException");
    } on PostgrestException catch (error) {
      return error;
    }
  }

  Map<String, dynamic> watchOp() => {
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
        "attempt": "att-a",
      };

  Map<String, dynamic> legacyOp() => {
        "t": "set",
        "by": "client-a",
        "client": "client-a",
        "date": "2026-12-30",
        "day": "push",
        "program": "prog",
        "exercise": "Squat",
        "set": 1,
        "field": "reps",
        "value": 5,
        "at": "2026-12-30T12:01:00Z",
      };

  test("PostgrestClient 2.9.1 surfaces body SQLSTATE codes", () async {
    final error = await rpcError(status: 500, code: "XX000", message: "internal error");
    expect(error.code, "XX000");
    expect(WatchSyncRequests.watchSharedTransient(code: error.code, message: error.message), true);
  });

  test("watch-shared 500 SQLSTATE errors stay queued and later phone-only ops proceed", () async {
    final cases = <(int, String, String)>[
      (500, "57014", "canceling statement due to statement timeout"),
      (500, "XX000", "internal error"),
      (503, "53300", "too many connections"),
      (503, "PGRST001", "could not connect to server"),
    ];
    for (final item in cases) {
      LiveLogOutbox.resetForTest();
      LiveLogOutbox.debugUserId = "client-a";
      LiveLogOutbox.debugRetryDelay = const Duration(days: 1);
      SharedPreferences.setMockInitialValues({});
      final error = await rpcError(status: item.$1, code: item.$2, message: item.$3);
      expect(error.code, item.$2);
      final sent = <String>[];
      var watchCalls = 0;
      LiveLogOutbox.debugSend = (op) async {
        if ((op["attempt"] ?? "").toString().isNotEmpty) {
          watchCalls++;
          throw error;
        }
        sent.add(op["exercise"].toString());
      };
      await LiveLogOutbox.add(watchOp());
      await LiveLogOutbox.add(legacyOp());
      final queued = await queuedOps();
      expect(queued.any((op) => op["attempt"] == "att-a"), true, reason: item.$2);
      expect(queued.any((op) => op["held"] == true), false, reason: item.$2);
      expect(sent, ["Squat"], reason: item.$2);
      expect(watchCalls, greaterThanOrEqualTo(LiveLogOutbox.watchSharedRetryBound), reason: item.$2);
    }
  });

  test("watch-shared authorization failures are held and never dropped", () async {
    final error = await rpcError(status: 400, code: "P0001", message: "Not allowed.");
    expect(error.code, "P0001");
    final sent = <String>[];
    LiveLogOutbox.debugSend = (op) async {
      if ((op["attempt"] ?? "").toString().isNotEmpty) throw error;
      sent.add(op["exercise"].toString());
    };
    LiveLogOutbox.debugRetryDelay = const Duration(days: 1);
    await LiveLogOutbox.add(watchOp());
    await LiveLogOutbox.add(legacyOp());
    final queued = await queuedOps();
    expect(queued.singleWhere((op) => op["attempt"] == "att-a")["held"], true);
    expect(sent, ["Squat"]);
  });
}
