import "dart:convert";
import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/utils/membership_entries.dart";
import "package:onefitness/data/models/client_plan.dart";

/// The SQL contract test reads supabase/tests/purchase_keys.json.
/// This test checks that file against the keys the app produces.
void main() {
  test("committed purchase keys match the app", () {
    final lines = File("supabase/tests/purchase_keys.json").readAsLinesSync().where((line) => line.trim().isNotEmpty);
    expect(lines.length, 4);
    for (final line in lines) {
      final row = jsonDecode(line) as Map<String, dynamic>;
      final raw = Map<String, dynamic>.from(row["entry"] as Map);
      final entry = ClientPlanEnrollment(
        planId: raw["planId"] as String,
        status: raw["status"] as String,
        startDate: raw["startDate"] as String,
        entryId: raw["entryId"] as String?,
        primary: raw["primary"] == true,
        paymentIntentId: raw["paymentIntentId"] as String?,
        maxSessionsOverride: raw["maxSessionsOverride"] as int?,
      );
      final index = row["index"] as int;
      expect(membershipEntryKey(entry, index), row["key"], reason: row["name"] as String);
      if ((entry.entryId ?? "").isEmpty) {
        final payment = entry.paymentIntentId ?? "";
        expect(
          membershipCancelKey(entry, index),
          "legacy:${entry.planId}:${entry.startDate}:$payment:$index",
        );
      }
    }
  });
}
