import "dart:io" show Platform;

import "package:flutter/foundation.dart";
import "package:flutter/services.dart";

/// Talks to the paired Apple Watch. Android, desktop, and a phone with no
/// watch stay silent. Failures never interrupt iPhone workout logging.
class WatchBridge {
  WatchBridge._();

  static const _channel = MethodChannel("com.onefitness/watch");

  static Future<void> authorizeWatch({
    required String clientId,
    required String accessToken,
    required String refreshToken,
  }) async {
    if (!_ios) return;
    try {
      await _channel.invokeMethod<void>("authorizeWatch", {
        "clientId": clientId,
        "accessToken": accessToken,
        "refreshToken": refreshToken,
      });
    } catch (_) {}
  }

  static Future<void> startWorkout({
    required String clientId,
    required String programId,
    required String dayId,
    required String attemptId,
  }) async {
    if (!_ios) return;
    try {
      await _channel.invokeMethod<void>("startWorkout", {
        "clientId": clientId,
        "programId": programId,
        "dayId": dayId,
        "attemptId": attemptId,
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
