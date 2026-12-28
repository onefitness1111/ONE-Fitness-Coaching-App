/// Stronger than the old six-character minimum. Signup, reset, and staff
/// password changes all use this same bar.
const kMinPasswordLength = 8;

/// Null when [password] meets the current standard.
String? passwordStrengthError(String password) {
  if (password.length < kMinPasswordLength) {
    return "Use at least $kMinPasswordLength characters.";
  }
  final hasLetter = RegExp(r"[A-Za-z]").hasMatch(password);
  final hasNumber = RegExp(r"[0-9]").hasMatch(password);
  if (!hasLetter || !hasNumber) {
    return "Use at least $kMinPasswordLength characters, including a letter and a number.";
  }
  return null;
}

/// The phone app opens this custom link from the reset email.
const kMobilePasswordResetRedirect = "onefitness://reset-password";

/// Same value as [kMobilePasswordResetRedirect]. Existing call sites keep this name.
const kPasswordResetRedirect = kMobilePasswordResetRedirect;

/// The website. Must be listed in Supabase Auth → Redirect URLs, exactly.
const kWebPasswordResetRedirect = "https://portal.onefitnessworkout.com/reset-password";

String passwordResetRedirectFor({required bool onWeb}) =>
    onWeb ? kWebPasswordResetRedirect : kMobilePasswordResetRedirect;

String passwordResetSentMessage({required bool onWeb}) => onWeb
    ? "Reset email sent. Open the link in this browser to choose a new password."
    : "Reset email sent. Open it on this phone.";

/// Null when the pair can be saved.
String? passwordChangeError(String next, String confirm) {
  final strength = passwordStrengthError(next);
  if (strength != null) return strength;
  if (next != confirm) return "Those passwords don't match.";
  return null;
}
