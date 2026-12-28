import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/auth/credential_hygiene.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test("clearing credentials empties the password controllers", () {
    final email = TextEditingController(text: "client@example.com");
    final password = TextEditingController(text: "secret-value");
    final again = TextEditingController(text: "secret-value");
    clearCredentialFields(email: email, password: password, passwordAgain: again);
    expect(password.text, isEmpty);
    expect(again.text, isEmpty);
    expect(email.text, "client@example.com");
    email.dispose();
    password.dispose();
    again.dispose();
  });
}
