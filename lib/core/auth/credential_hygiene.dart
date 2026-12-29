import "package:flutter/services.dart";
import "package:flutter/widgets.dart";

/// Clears a password field and tells the browser not to keep the value in
/// the page. Call after sign-in succeeds, after it fails, and on sign-out.
void clearCredentialFields({
  TextEditingController? email,
  TextEditingController? password,
  TextEditingController? passwordAgain,
}) {
  password?.clear();
  passwordAgain?.clear();
  // Email is not a secret, but a failed sign-in should not leave the
  // password sitting in the controller, the DOM input, or the semantics tree.
  TextInput.finishAutofillContext(shouldSave: false);
}

/// Drops keyboard focus so Flutter web releases the hidden text-editing
/// element that otherwise stays populated after the login screen closes.
void releaseCredentialFocus() {
  FocusManager.instance.primaryFocus?.unfocus();
  TextInput.finishAutofillContext(shouldSave: false);
}
