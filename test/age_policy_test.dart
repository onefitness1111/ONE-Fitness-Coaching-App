import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/utils/age_policy.dart";

void main() {
  test("under 13 cannot register", () {
    final decision = decideClientAge(birthday: "2016-12-28");
    expect(decision.allowed, isFalse);
    expect(decision.error, contains("13 and older"));
  });

  test("ages 13 to 17 need a parent or guardian", () {
    final blocked = decideClientAge(birthday: "2011-06-01");
    expect(blocked.allowed, isFalse);
    expect(blocked.needsGuardian, isTrue);

    final allowed = decideClientAge(
      birthday: "2011-06-01",
      guardianName: "Jordan Hale",
      guardianConsent: true,
    );
    expect(allowed.allowed, isTrue);
    expect(allowed.needsGuardian, isTrue);
  });

  test("18 and older do not need a guardian", () {
    final decision = decideClientAge(birthday: "2000-01-01");
    expect(decision.allowed, isTrue);
    expect(decision.needsGuardian, isFalse);
  });
}
