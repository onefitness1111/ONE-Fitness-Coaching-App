import "dart:convert";
import "dart:io";

import "package:onefitness/core/watch/watch_sync_requests.dart";

/// Emits the phone request bodies from the real Dart builders.
void main(List<String> args) {
  final out = args.isEmpty ? "supabase/unapplied/watch-sync/contract_dart.json" : args.first;
  final now = DateTime.now().toUtc().toIso8601String();
  final today = DateTime.now().toUtc().toIso8601String().substring(0, 10);
  final own = WatchSyncRequests.watchSetParams({
    "date": today,
    "day": "day-contract",
    "program": "prog-1",
    "exercise": "Bench Press",
    "set": 1,
    "field": "weight",
    "value": 135,
    "attempt": "att-contract-dart-live",
    "at": now,
  }, coachWrite: false);
  final coach = WatchSyncRequests.watchSetParams({
    "client": "10000000-0000-0000-0000-000000000004",
    "date": today,
    "day": "day-contract",
    "program": "prog-1",
    "exercise": "Bench Press",
    "set": 1,
    "field": "reps",
    "value": 8,
    "attempt": "att-contract-dart-live",
    "at": now,
  }, coachWrite: true);
  final start = WatchSyncRequests.startAttemptParams(
    clientId: "10000000-0000-0000-0000-000000000004",
    date: today,
    dayId: "day-contract",
    programId: "prog-1",
    attemptId: "att-contract-dart-live",
    startedAt: now,
  );
  File(out).writeAsStringSync(const JsonEncoder.withIndent("  ").convert({
    "own_set": {"path": "/rpc/${WatchSyncRequests.ownSetRpc}", "body": own},
    "coach_set": {"path": "/rpc/${WatchSyncRequests.coachSetRpc}", "body": coach},
    "start": {"path": "/rpc/${WatchSyncRequests.startAttemptRpc}", "body": start},
  }));
}
