import "browser_path.dart";

/// A plan or free-assessment choice carried from the marketing site through
/// login and account creation.
class PortalIntent {
  const PortalIntent({this.planKey, this.freeAssessment = false});

  final String? planKey;
  final bool freeAssessment;

  bool get isEmpty => (planKey == null || planKey!.isEmpty) && !freeAssessment;

  static const empty = PortalIntent();
}

const _planStorageKey = "onefitness.portal.plan";
const _assessmentStorageKey = "onefitness.portal.assessment";

PortalIntent parsePortalIntent(Uri uri) {
  final plan = uri.queryParameters["plan"]?.trim();
  final intent = uri.queryParameters["intent"]?.trim();
  return PortalIntent(
    planKey: (plan == null || plan.isEmpty) ? null : plan,
    freeAssessment: intent == "free-assessment",
  );
}

/// Reads the address, then falls back to what this browser tab already saved.
PortalIntent loadPortalIntent(Uri? uri) {
  final fromUri = uri == null ? PortalIntent.empty : parsePortalIntent(uri);
  if (!fromUri.isEmpty) {
    savePortalIntent(fromUri);
    return fromUri;
  }
  final plan = readSessionValue(_planStorageKey);
  final assessment = readSessionValue(_assessmentStorageKey) == "1";
  return PortalIntent(
    planKey: (plan == null || plan.isEmpty) ? null : plan,
    freeAssessment: assessment,
  );
}

void savePortalIntent(PortalIntent intent) {
  if (intent.planKey != null && intent.planKey!.isNotEmpty) {
    writeSessionValue(_planStorageKey, intent.planKey!);
  }
  if (intent.freeAssessment) writeSessionValue(_assessmentStorageKey, "1");
}

void clearPortalPlanIntent() => writeSessionValue(_planStorageKey, "");

void clearPortalAssessmentIntent() => writeSessionValue(_assessmentStorageKey, "");
