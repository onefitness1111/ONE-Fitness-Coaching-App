import "merge_token_utils.dart";

/// Client accounts: 13 and older. Ages 13–17 need a parent or guardian.
/// Under 13 cannot register. Coaches stay 18 or older.
const kClientMinimumAge = 13;
const kAdultAge = 18;

class ClientAgeDecision {
  const ClientAgeDecision._({
    required this.allowed,
    required this.needsGuardian,
    this.error,
    this.age,
  });

  final bool allowed;
  final bool needsGuardian;
  final String? error;
  final int? age;

  static const missingBirthday = ClientAgeDecision._(
    allowed: false,
    needsGuardian: false,
    error: "Enter your birthday so we can confirm you can create an account.",
  );
}

/// [birthday] is yyyy-MM-dd. Guardian fields are required only for ages 13–17.
ClientAgeDecision decideClientAge({
  required String? birthday,
  String? guardianName,
  bool guardianConsent = false,
}) {
  final age = ageFromBirthday(birthday);
  if (age == null) return ClientAgeDecision.missingBirthday;
  if (age < kClientMinimumAge) {
    return ClientAgeDecision._(
      allowed: false,
      needsGuardian: false,
      age: age,
      error: "ONE Fitness accounts are for clients 13 and older.",
    );
  }
  if (age < kAdultAge) {
    final name = guardianName?.trim() ?? "";
    if (name.isEmpty || !guardianConsent) {
      return ClientAgeDecision._(
        allowed: false,
        needsGuardian: true,
        age: age,
        error: "A parent or guardian must consent for clients ages 13 to 17.",
      );
    }
    return ClientAgeDecision._(allowed: true, needsGuardian: true, age: age);
  }
  return ClientAgeDecision._(allowed: true, needsGuardian: false, age: age);
}

bool clientNeedsGuardian(String? birthday) {
  final age = ageFromBirthday(birthday);
  return age != null && age >= kClientMinimumAge && age < kAdultAge;
}
