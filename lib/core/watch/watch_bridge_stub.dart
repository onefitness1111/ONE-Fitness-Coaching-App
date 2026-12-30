/// Web and tests have no Apple Watch. Every call is a no-op.
class WatchBridge {
  WatchBridge._();

  static Future<void> authorizeWatch({
    required String clientId,
    required String accessToken,
    Map<String, Object?>? prefs,
  }) async {}

  static Future<void> clearWatchSession() async {}

  static Future<void> finishWorkout({required String attemptId, required String clientId}) async {}

  static void listenForWatchEvents() {}

  static Future<void> startWorkout({
    required String clientId,
    required String programId,
    required String dayId,
    required String attemptId,
    String activityType = "strength",
  }) async {}

  static Future<bool> isWatchAvailable() async => false;
}
