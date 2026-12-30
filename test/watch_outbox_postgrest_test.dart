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

  PostgrestClient mockClient(
    Future<http.Response> Function(http.Request request) handler,
  ) {
    return PostgrestClient(
      "http://postgrest.test",
      httpClient: MockClient(handler),
      retryEnabled: false,
    );
  }

  http.Response jsonError(http.Request request, int status, String code, String message) {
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
  }

  Future<PostgrestException> rpcError({
    required int status,
    required String code,
    required String message,
  }) async {
    final client = mockClient((request) async => jsonError(request, status, code, message));
    try {
      await client.rpc("watch_upsert_own_set", params: {"p_attempt": "att-a"});
      fail("expected PostgrestException");
    } on PostgrestException catch (error) {
      return error;
    }
  }

  Future<void> sendThroughClient(PostgrestClient client, Map<String, dynamic> op) async {
    final attempt = (op["attempt"] ?? "").toString();
    if (attempt.isNotEmpty) {
      final coachWrite = op["client"] != op["by"];
      await client.rpc(
        WatchSyncRequests.watchSetRpc(coachWrite: coachWrite),
        params: WatchSyncRequests.watchSetParams(op, coachWrite: coachWrite),
      );
      return;
    }
    await client.rpc(
      WatchSyncRequests.legacySetRpc,
      params: WatchSyncRequests.legacySetParams(op),
    );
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

  test("watch-shared JWT failures stay queued and retry through PostgrestClient", () async {
    final cases = <(int, String, String)>[
      (401, "PGRST301", "JWT expired"),
      (401, "PGRST303", "JWT expired"),
      (401, "401", "invalid JWT"),
    ];
    for (final item in cases) {
      LiveLogOutbox.resetForTest();
      LiveLogOutbox.debugUserId = "client-a";
      LiveLogOutbox.debugRetryDelay = const Duration(days: 1);
      SharedPreferences.setMockInitialValues({});
      var calls = 0;
      final client = mockClient((request) async {
        calls++;
        return jsonError(request, item.$1, item.$2, item.$3);
      });
      final probe = await rpcError(status: item.$1, code: item.$2, message: item.$3);
      expect(probe.code, item.$2);
      expect(
        WatchSyncRequests.watchSharedAuthRetry(code: probe.code, message: probe.message),
        true,
        reason: item.$2,
      );
      LiveLogOutbox.debugSend = (op) => sendThroughClient(client, op);
      await LiveLogOutbox.add(watchOp());
      final queued = await queuedOps();
      expect(queued.single["attempt"], "att-a", reason: item.$2);
      expect(queued.single["held"], isNot(true), reason: item.$2);
      expect(calls, greaterThan(1), reason: item.$2);
    }
  });

  test("watch-shared capability loss stays queued and is not held", () async {
    final cases = <(int, String, String)>[
      (404, "PGRST202", "Could not find the function public.watch_upsert_own_set"),
      (403, "42501", "permission denied for function watch_upsert_own_set"),
    ];
    for (final item in cases) {
      LiveLogOutbox.resetForTest();
      LiveLogOutbox.debugUserId = "client-a";
      LiveLogOutbox.debugRetryDelay = const Duration(days: 1);
      SharedPreferences.setMockInitialValues({});
      var calls = 0;
      final client = mockClient((request) async {
        calls++;
        return jsonError(request, item.$1, item.$2, item.$3);
      });
      final probe = await rpcError(status: item.$1, code: item.$2, message: item.$3);
      expect(probe.code, item.$2);
      LiveLogOutbox.debugSend = (op) => sendThroughClient(client, op);
      await LiveLogOutbox.add(watchOp());
      final queued = await queuedOps();
      expect(queued.single["attempt"], "att-a", reason: item.$2);
      expect(queued.single["held"], isNot(true), reason: item.$2);
      expect(calls, greaterThan(1), reason: item.$2);
    }
  });

  test("a newer write replaces a held watch-shared op", () async {
    final error = await rpcError(status: 400, code: "P0001", message: "Not allowed.");
    var fail = true;
    final client = mockClient((request) async {
      if (fail) return jsonError(request, 400, "P0001", "Not allowed.");
      return http.Response("{}", 200, headers: {"content-type": "application/json"}, request: request);
    });
    LiveLogOutbox.debugRetryDelay = const Duration(days: 1);
    LiveLogOutbox.debugSend = (op) => sendThroughClient(client, op);
    await LiveLogOutbox.add(watchOp());
    var queued = await queuedOps();
    expect(queued.single["held"], true);
    fail = false;
    await LiveLogOutbox.add({...watchOp(), "value": 9});
    queued = await queuedOps();
    expect(queued, isEmpty);
    expect(error.code, "P0001");
  });

  test("retry metadata is not sent to the watch RPC", () async {
    Map<String, dynamic>? body;
    var calls = 0;
    final client = mockClient((request) async {
      calls++;
      body = jsonDecode(request.body) as Map<String, dynamic>;
      if (calls == 1) return jsonError(request, 500, "XX000", "internal error");
      return http.Response("{}", 200, headers: {"content-type": "application/json"}, request: request);
    });
    LiveLogOutbox.debugRetryDelay = const Duration(days: 1);
    LiveLogOutbox.debugSend = (op) => sendThroughClient(client, op);
    await LiveLogOutbox.add(watchOp());
    await queuedOps();
    expect(calls, greaterThan(1));
    expect(body, isNotNull);
    expect(body!.containsKey("tries"), false);
    expect(body!.containsKey("held"), false);
    expect(body!["p_attempt"], "att-a");
  });
}
