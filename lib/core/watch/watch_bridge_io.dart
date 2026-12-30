import "dart:io" show Platform;

import "package:flutter/foundation.dart";
import "package:flutter/services.dart";

import "watch_handoff.dart";

/// Talks to the paired Apple Watch. Android, desktop, and a phone with no
/// watch stay silent. Failures never interrupt iPhone workout logging.
class WatchBridge {
  WatchBridge._();

  static const _channel = MethodChannel("com.onefitness/watch");

  static Future<void> authorizeWatch({
    required String clientId,
    required String accessToken,
    Map<String, Object?>? prefs,
  }) async {
    if (!_ios) return;
    try {
      await _channel.invokeMethod<void>("authorizeWatch", {
        "clientId": clientId,
        "accessToken": accessToken,
        if (prefs != null) "prefs": prefs,
      });
    } catch (_) {}
  }

  static Future<void> clearWatchSession() async {
    if (!_ios) return;
    try {
      await _channel.invokeMethod<void>("clearWatchSession");
    } catch (_) {}
  }

  static Future<void> finishWorkout({required String attemptId, required String clientId}) async {
    if (!_ios) return;
    try {
      await _channel.invokeMethod<void>("finishWorkout", {"attemptId": attemptId, "clientId": clientId});
    } catch (_) {}
  }

  static void listenForWatchEvents() {
    if (!_ios) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method != "watchEvent") return;
      final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
      final type = args["type"]?.toString() ?? "";
      if (type == "session") {
        WatchHandoff.instance.rememberSession(
          clientId: args["clientId"]?.toString() ?? "",
          programId: args["programId"]?.toString() ?? "",
          dayId: args["dayId"]?.toString() ?? "",
          attemptId: args["attemptId"]?.toString() ?? "",
        );
      } else if (type == "finish") {
        WatchHandoff.instance.rememberFinish(args["attemptId"]?.toString() ?? "");
      }
    });
  }

  static Future<void> startWorkout({
    required String clientId,
    required String programId,
    required String dayId,
    required String attemptId,
    String activityType = "strength",
  }) async {
    if (!_ios) return;
    try {
      await _channel.invokeMethod<void>("startWorkout", {
        "clientId": clientId,
        "programId": programId,
        "dayId": dayId,
        "attemptId": attemptId,
        "activityType": activityType,
      });
    } catch (_) {}
  }

  static Future<bool> isWatchAvailable() async {
    if (!_ios) return false;
    try {
      return await _channel.invokeMethod<bool>("isWatchAvailable") ?? false;
    } catch (_) {
      return false;
    }
  }

  static bool get _ios => !kIsWeb && Platform.isIOS;
}
