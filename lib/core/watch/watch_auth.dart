/// Watch authorization fails closed.
///
/// [roleProvider] defaults to client before the account role is known, so it
/// is not proof. A token is sent only after the account is confirmed as the
/// signed-in client. Staff tokens are never sent. While the role is unknown,
/// the watch is left alone and no token is sent. Once the role loads, a real
/// client is authorized and a coach or owner clears the watch.
enum WatchAuthAction { wait, authorize, clear }

WatchAuthAction watchAuthAction({
  required bool hasSession,
  required bool signedOut,
  required bool clientConfirmed,
  required bool staffConfirmed,
  required String sessionUserId,
  required String confirmedClientId,
}) {
  if (signedOut || !hasSession) return WatchAuthAction.clear;
  if (staffConfirmed) return WatchAuthAction.clear;
  if (clientConfirmed &&
      sessionUserId.isNotEmpty &&
      confirmedClientId.isNotEmpty &&
      sessionUserId == confirmedClientId) {
    return WatchAuthAction.authorize;
  }
  return WatchAuthAction.wait;
}
