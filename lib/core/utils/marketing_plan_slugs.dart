import "../../data/models/membership_plan.dart";

/// Slugs the public marketing site puts on Buy links.
/// Live plan ids are assigned in the gym database, so a slug is matched to
/// the current catalog by kind, session count, and price.
class MarketingPlanSlug {
  const MarketingPlanSlug({
    required this.slug,
    required this.kind,
    required this.maxSessions,
    required this.priceCents,
  });

  final String slug;
  final PlanKind kind;
  final int maxSessions;
  final int priceCents;
}

const kMarketingPlanSlugs = <MarketingPlanSlug>[
  MarketingPlanSlug(slug: "semi-private-monthly-8", kind: PlanKind.membership, maxSessions: 8, priceCents: 28000),
  MarketingPlanSlug(slug: "semi-private-monthly-10", kind: PlanKind.membership, maxSessions: 10, priceCents: 32500),
  MarketingPlanSlug(slug: "semi-private-monthly-12", kind: PlanKind.membership, maxSessions: 12, priceCents: 34800),
  MarketingPlanSlug(slug: "semi-private-monthly-16", kind: PlanKind.membership, maxSessions: 16, priceCents: 43200),
  MarketingPlanSlug(slug: "semi-private-monthly-20", kind: PlanKind.membership, maxSessions: 20, priceCents: 48000),
  MarketingPlanSlug(slug: "semi-private-package-8", kind: PlanKind.package, maxSessions: 8, priceCents: 36000),
  MarketingPlanSlug(slug: "semi-private-package-10", kind: PlanKind.package, maxSessions: 10, priceCents: 44000),
  MarketingPlanSlug(slug: "semi-private-package-16", kind: PlanKind.package, maxSessions: 16, priceCents: 67200),
  MarketingPlanSlug(slug: "semi-private-package-20", kind: PlanKind.package, maxSessions: 20, priceCents: 80000),
  MarketingPlanSlug(slug: "semi-private-package-50", kind: PlanKind.package, maxSessions: 50, priceCents: 170000),
  MarketingPlanSlug(slug: "one-on-one-8", kind: PlanKind.package, maxSessions: 8, priceCents: 76000),
  MarketingPlanSlug(slug: "one-on-one-20", kind: PlanKind.package, maxSessions: 20, priceCents: 154000),
  MarketingPlanSlug(slug: "one-on-one-36", kind: PlanKind.package, maxSessions: 36, priceCents: 270000),
  MarketingPlanSlug(slug: "personalized-workout-program", kind: PlanKind.program, maxSessions: 0, priceCents: 7000),
  MarketingPlanSlug(slug: "nutrition-program", kind: PlanKind.nutritionProgram, maxSessions: 0, priceCents: 3000),
];

/// Live rows sometimes store nutrition as `program`. Price separates the two.
bool _kindMatches(MembershipPlan plan, PlanKind wanted) {
  if (plan.kind == wanted) return true;
  if (wanted == PlanKind.nutritionProgram && plan.kind == PlanKind.program && plan.priceCents == 3000) {
    return true;
  }
  if (wanted == PlanKind.program && plan.kind == PlanKind.nutritionProgram && plan.priceCents == 7000) {
    return true;
  }
  return false;
}

/// Returns the live plan id for a marketing slug or a raw plan id.
String? resolveMarketingPlanId(String raw, List<MembershipPlan> plans) {
  final key = raw.trim();
  if (key.isEmpty) return null;
  for (final plan in plans) {
    if (plan.id == key) return plan.id;
  }
  MarketingPlanSlug? spec;
  for (final row in kMarketingPlanSlugs) {
    if (row.slug == key) spec = row;
  }
  if (spec == null) return null;
  final matches = plans.where((plan) {
    if (!_kindMatches(plan, spec!.kind)) return false;
    if (plan.priceCents != spec.priceCents) return false;
    if (spec.maxSessions > 0 && (plan.maxSessions ?? 0) != spec.maxSessions) return false;
    return planInClientCatalog(plan);
  }).toList();
  if (matches.length == 1) return matches.first.id;
  return null;
}

String programOfferCopy(MembershipPlan plan) {
  final nutrition = plan.priceCents == 3000 || plan.kind == PlanKind.nutritionProgram;
  if (nutrition) {
    return "Personalized nutrition program: \$30/month. Includes one coaching call per month plus help through the ONE Fitness app chat. At least 10 weeks is recommended for best results. That is a recommendation, not a required commitment.";
  }
  return "Personalized workout program: \$70/month. Includes one coaching call per month plus help through the ONE Fitness app chat. At least 10 weeks is recommended for best results. That is a recommendation, not a required commitment. Workout and nutrition together are \$100/month and include two coaching calls per month.";
}
