import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/watch/watch_auth.dart";

void main() {
  test("unknown role does not send a watch token", () {
    expect(
      watchAuthAction(
        hasSession: true,
        signedOut: false,
        clientConfirmed: false,
        staffConfirmed: false,
        sessionUserId: "user-1",
        confirmedClientId: "",
      ),
      WatchAuthAction.wait,
    );
  });

  test("default client role is not confirmation", () {
    expect(
      watchAuthAction(
        hasSession: true,
        signedOut: false,
        clientConfirmed: false,
        staffConfirmed: false,
        sessionUserId: "coach-1",
        confirmedClientId: "coach-1",
      ),
      WatchAuthAction.wait,
    );
  });

  test("a confirmed client is authorized after the role loads", () {
    expect(
      watchAuthAction(
        hasSession: true,
        signedOut: false,
        clientConfirmed: true,
        staffConfirmed: false,
        sessionUserId: "client-1",
        confirmedClientId: "client-1",
      ),
      WatchAuthAction.authorize,
    );
  });

  test("a confirmed coach or owner clears the watch", () {
    expect(
      watchAuthAction(
        hasSession: true,
        signedOut: false,
        clientConfirmed: false,
        staffConfirmed: true,
        sessionUserId: "owner-1",
        confirmedClientId: "",
      ),
      WatchAuthAction.clear,
    );
  });

  test("a loaded client id must equal the auth user id", () {
    expect(
      watchAuthAction(
        hasSession: true,
        signedOut: false,
        clientConfirmed: true,
        staffConfirmed: false,
        sessionUserId: "client-1",
        confirmedClientId: "demo-alex",
      ),
      WatchAuthAction.wait,
    );
  });

  test("sign-out clears the watch", () {
    expect(
      watchAuthAction(
        hasSession: false,
        signedOut: true,
        clientConfirmed: false,
        staffConfirmed: false,
        sessionUserId: "",
        confirmedClientId: "",
      ),
      WatchAuthAction.clear,
    );
  });
}
