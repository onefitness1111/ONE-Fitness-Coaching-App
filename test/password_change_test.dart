import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/auth/password_rules.dart";

void main() {
  test("a new password has to be long enough and match", () {
    expect(passwordChangeError("short", "short"), isNotNull);
    expect(passwordChangeError("longenough", "longenough"), isNotNull);
    expect(passwordChangeError("letter12", "different"), "Those passwords don't match.");
    expect(passwordChangeError("letter12", "letter12"), isNull);
    expect(kPasswordResetRedirect, "onefitness://reset-password");
  });
}
