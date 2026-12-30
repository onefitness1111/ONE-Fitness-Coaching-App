import "dart:convert";

import "../../data/models/client_plan.dart";

/// Full enrollment snapshot. A price, expiry, allowance, primary flag, or
/// cancellation change is a different snapshot.
String planSnapshotKey(ClientPlanEnrollment entry) => jsonEncode(entry.toJson());

bool samePlanSnapshot(List<ClientPlanEnrollment> current, List<ClientPlanEnrollment> expected) {
  if (current.length != expected.length) return false;
  for (var i = 0; i < current.length; i++) {
    if (planSnapshotKey(current[i]) != planSnapshotKey(expected[i])) return false;
  }
  return true;
}

/// The JSON the editor started from. Prefer the row that was loaded, so the
/// locked write compares the same document the database stored.
List<dynamic> originalPlansSnapshot({
  required List<ClientPlanEnrollment> expected,
  List<dynamic>? expectedJson,
}) {
  if (expectedJson != null) return expectedJson;
  return [for (final entry in expected) entry.toJson()];
}
