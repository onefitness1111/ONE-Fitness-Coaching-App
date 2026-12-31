import "dart:convert";

import "../../data/models/nutrition_plan.dart";
import "../../data/models/program_day.dart";
import "../supabase/supabase_service.dart";

/// Stable snapshot of the workout editor, used to refuse an apply when the
/// program changed under the preview.
String workoutAdjustFingerprint({
  required String name,
  required List<ProgramDay> days,
}) {
  return jsonEncode({
    "name": name,
    "days": [for (final day in days) SupabaseService.programDayJson(day)],
  });
}

String nutritionAdjustFingerprint(NutritionPlan plan) =>
    jsonEncode(SupabaseService.nutritionPlanJson(plan));

bool programChangedUnderPreview({
  required String previewFingerprint,
  required String currentFingerprint,
}) =>
    previewFingerprint != currentFingerprint;

const adjustUnavailableText =
    "Adjust with AI isn't on the server yet. Deploy the adjust functions, then try again. Nothing was changed.";

const adjustConflictText =
    "This program changed while the preview was open. Nothing was overwritten. Preview again if you still want the change.";

String adjustErrorText(Object error) {
  final raw = error.toString().replaceFirst("Exception: ", "").trim();
  final lower = raw.toLowerCase();
  if (lower.contains("not found") ||
      lower.contains("requested function was not found") ||
      lower.contains("404") ||
      lower.contains("failed to send a request")) {
    return adjustUnavailableText;
  }
  if (raw.isEmpty) return "Couldn't preview that change. Nothing was changed.";
  return raw;
}

class AdjustReviewRow {
  const AdjustReviewRow({
    required this.title,
    required this.badge,
    required this.before,
    required this.after,
  });

  final String title;
  final String badge;
  final List<String> before;
  final List<String> after;

  static AdjustReviewRow fromJson(Map<String, dynamic> json) => AdjustReviewRow(
        title: json["title"]?.toString() ?? "",
        badge: json["badge"]?.toString() ?? "Edited",
        before: _strings(json["before"]),
        after: _strings(json["after"]),
      );
}

class AdjustReview {
  const AdjustReview({this.changed = const [], this.unchanged = const []});

  final List<AdjustReviewRow> changed;
  final List<String> unchanged;

  static AdjustReview fromJson(dynamic json) {
    if (json is! Map) return const AdjustReview();
    final changed = <AdjustReviewRow>[];
    for (final row in (json["changed"] as List? ?? const [])) {
      if (row is Map) changed.add(AdjustReviewRow.fromJson(row.cast<String, dynamic>()));
    }
    return AdjustReview(changed: changed, unchanged: _strings(json["unchanged"]));
  }
}

class WorkoutAdjustPreview {
  const WorkoutAdjustPreview({
    required this.ok,
    required this.status,
    required this.days,
    required this.review,
    this.clarification,
    this.warnings = const [],
    this.refusals = const [],
    this.fingerprint,
  });

  final bool ok;
  final String status;
  final List<ProgramDay> days;
  final AdjustReview review;
  final String? clarification;
  final List<String> warnings;
  final List<String> refusals;
  final String? fingerprint;
}

class NutritionAdjustPreview {
  const NutritionAdjustPreview({
    required this.ok,
    required this.status,
    required this.plan,
    required this.review,
    this.clarification,
    this.warnings = const [],
    this.refusals = const [],
    this.fingerprint,
  });

  final bool ok;
  final String status;
  final NutritionPlan plan;
  final AdjustReview review;
  final String? clarification;
  final List<String> warnings;
  final List<String> refusals;
  final String? fingerprint;
}

List<String> _strings(dynamic value) {
  if (value is! List) return const [];
  return [for (final item in value) item.toString()];
}

WorkoutAdjustPreview workoutAdjustPreviewFromMap(Map<String, dynamic> json, {required List<ProgramDay> fallbackDays}) {
  final daysJson = json["programDays"] ?? json["program"]?["programDays"] ?? json["program"]?["days"];
  final days = <ProgramDay>[];
  if (daysJson is List) {
    for (final row in daysJson) {
      if (row is Map) days.add(SupabaseService.programDayFromMap(row.cast<String, dynamic>()));
    }
  }
  return WorkoutAdjustPreview(
    ok: json["ok"] == true,
    status: json["status"]?.toString() ?? (json["ok"] == true ? "ok" : "unclear"),
    days: days.isEmpty ? fallbackDays : days,
    review: AdjustReview.fromJson(json["review"]),
    clarification: json["clarification"]?.toString(),
    warnings: _strings(json["warnings"]),
    refusals: _strings(json["refusals"]),
    fingerprint: json["fingerprint"]?.toString(),
  );
}

NutritionAdjustPreview nutritionAdjustPreviewFromMap(Map<String, dynamic> json, {required NutritionPlan fallback}) {
  final plan = SupabaseService.nutritionPlanFromMap(json["plan"]) ?? fallback;
  return NutritionAdjustPreview(
    ok: json["ok"] == true,
    status: json["status"]?.toString() ?? (json["ok"] == true ? "ok" : "unclear"),
    plan: plan,
    review: AdjustReview.fromJson(json["review"]),
    clarification: json["clarification"]?.toString(),
    warnings: _strings(json["warnings"]),
    refusals: _strings(json["refusals"]),
    fingerprint: json["fingerprint"]?.toString(),
  );
}
