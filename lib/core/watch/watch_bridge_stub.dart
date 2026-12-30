/// Web and tests have no Apple Watch. Every call is a no-op.
class WatchBridge {
  WatchBridge._();

  static Future<void> authorizeWatch({
    required String clientId,
    required String accessToken,
    required String refreshToken,
  }) async {}

  static Future<void> startWorkout({
    required String clientId,
    required String programId,
    required String dayId,
    required String attemptId,
  }) async {}

  static Future<bool> isWatchAvailable() async => false;
}
