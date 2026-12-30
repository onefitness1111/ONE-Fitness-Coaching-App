import "dart:convert";

import "../../data/models/client_plan.dart";

const plansConflictMessage =
    "This client's plans were just updated. Check the latest details and try again.";

/// Full enrollment snapshot, including keys the app does not model.
String planSnapshotKey(ClientPlanEnrollment entry) => jsonEncode(entry.toJson());

bool samePlanSnapshot(List<ClientPlanEnrollment> current, List<ClientPlanEnrollment> expected) {
  if (current.length != expected.length) return false;
  for (var i = 0; i < current.length; i++) {
    if (planSnapshotKey(current[i]) != planSnapshotKey(expected[i])) return false;
  }
  return true;
}

Object? _canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => key.toString()).toList()..sort();
    return {for (final key in keys) key: _canonical(value[key])};
  }
  if (value is List) return [for (final item in value) _canonical(item)];
  return value;
}

bool samePlansJson(Object? current, Object? expected) =>
    jsonEncode(_canonical(current ?? const [])) == jsonEncode(_canonical(expected ?? const []));

/// The JSON the editor started from. Each enrollment carries the row it
/// was loaded from, so the locked write compares the stored document.
List<dynamic> originalPlansSnapshot({
  required List<ClientPlanEnrollment> expected,
  List<dynamic>? expectedJson,
}) {
  if (expected.every((entry) => entry.sourceJson != null)) {
    return [for (final entry in expected) entry.toJson()];
  }
  if (expectedJson != null) return expectedJson;
  return [for (final entry in expected) entry.toJson()];
}
