import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/live_log/workout_attempt.dart";
import "package:onefitness/core/watch/watch_bridge.dart";
import "package:onefitness/core/watch/watch_handoff.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late WorkoutAttemptStore attempts;

  setUp(() {
    WatchHandoff.instance.clear();
    attempts = WorkoutAttemptStore();
    attempts.debugReset();
  });

  test("watch bridge stays silent when no watch channel is registered", () async {
    await WatchBridge.authorizeWatch(
      clientId: "sample-client",
      accessToken: "token",
    );
    await WatchBridge.startWorkout(
      clientId: "sample-client",
      programId: "prog",
      dayId: "day",
      attemptId: "attempt",
    );
    await WatchBridge.finishWorkout(attemptId: "attempt", clientId: "client");
    await WatchBridge.clearWatchSession();
    expect(await WatchBridge.isWatchAvailable(), isFalse);
  });

  test("no watch leaves the phone attempt id unchanged", () {
    final first = attempts.openOrCreate(
      clientId: "client",
      programId: "prog",
      dayId: "day",
      sessionId: "",
    );
    final again = attempts.openOrCreate(
      clientId: "client",
      programId: "prog",
      dayId: "day",
      sessionId: "",
    );
    expect(again.id, first.id);
    expect(WatchHandoff.instance.attemptFor(clientId: "client", programId: "prog", dayId: "day"), isNull);
  });

  test("phone start reuses the watch attempt for the same day", () {
    WatchHandoff.instance.rememberSession(
      clientId: "client",
      programId: "prog",
      dayId: "day",
      attemptId: "watch-attempt",
    );
    final attempt = attempts.openOrCreate(
      clientId: "client",
      programId: "prog",
      dayId: "day",
      sessionId: "",
    );
    expect(attempt.id, "watch-attempt");
  });

  test("a different day does not reuse the watch attempt", () {
    WatchHandoff.instance.rememberSession(
      clientId: "client",
      programId: "prog",
      dayId: "push",
      attemptId: "watch-attempt",
    );
    final attempt = attempts.openOrCreate(
      clientId: "client",
      programId: "prog",
      dayId: "pull",
      sessionId: "",
    );
    expect(attempt.id, isNot("watch-attempt"));
  });

  test("a finished watch attempt is not reused", () {
    WatchHandoff.instance.rememberSession(
      clientId: "client",
      programId: "prog",
      dayId: "day",
      attemptId: "watch-attempt",
    );
    WatchHandoff.instance.rememberFinish("watch-attempt");
    expect(
      WatchHandoff.instance.attemptFor(clientId: "client", programId: "prog", dayId: "day"),
      isNull,
    );
  });

  test("a focused phone field is not overwritten by a watch value", () {
    expect(watchRemoteMayWriteField(fieldHasFocus: true), isFalse);
    expect(watchRemoteMayWriteField(fieldHasFocus: false), isTrue);
  });
}
