import "package:flutter/foundation.dart";

/// Invisible phone/watch workout handoff. No screen reads this for layout.
/// A phone with no paired watch never stores a watch attempt, so Start
/// Workout keeps the same attempt id it uses today.
class WatchHandoff {
  WatchHandoff._();
  static final instance = WatchHandoff._();
  final ValueNotifier<int> finishTick = ValueNotifier<int>(0);
  final ValueNotifier<int> sessionTick = ValueNotifier<int>(0);

  String? clientId;
  String? programId;
  String? dayId;
  String? attemptId;
  String? endedAttemptId;

  void rememberSession({
    required String clientId,
    required String programId,
    required String dayId,
    required String attemptId,
  }) {
    if (clientId.isEmpty || programId.isEmpty || dayId.isEmpty || attemptId.isEmpty) return;
    this.clientId = clientId;
    this.programId = programId;
    this.dayId = dayId;
    this.attemptId = attemptId;
    sessionTick.value++;
  }

  void rememberFinish(String attemptId) {
    if (attemptId.isEmpty) return;
    endedAttemptId = attemptId;
    finishTick.value++;
  }

  /// Reuse the watch attempt only when the same client, program, and day
  /// are already open on the watch. Otherwise the phone keeps its own id.
  String? attemptFor({
    required String clientId,
    required String programId,
    required String dayId,
  }) {
    if (this.clientId == clientId &&
        this.programId == programId &&
        this.dayId == dayId &&
        (attemptId ?? "").isNotEmpty &&
        endedAttemptId != attemptId) {
      return attemptId;
    }
    return null;
  }

  void clear() {
    clientId = null;
    programId = null;
    dayId = null;
    attemptId = null;
    endedAttemptId = null;
  }
}

/// Incoming watch values never replace a field the client is typing.
bool watchRemoteMayWriteField({required bool fieldHasFocus}) => !fieldHasFocus;
