import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/watch/watch_bridge.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("watch bridge stays silent when no watch channel is registered", () async {
    await WatchBridge.authorizeWatch(
      clientId: "sample-client",
      accessToken: "token",
      refreshToken: "refresh",
    );
    await WatchBridge.startWorkout(
      clientId: "sample-client",
      programId: "prog",
      dayId: "day",
      attemptId: "attempt",
    );
    expect(await WatchBridge.isWatchAvailable(), isFalse);
  });
}
