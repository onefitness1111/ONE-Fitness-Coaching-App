import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/utils/marketing_plan_slugs.dart";
import "package:onefitness/core/web/portal_intent.dart";
import "package:onefitness/data/models/membership_plan.dart";

void main() {
  test("marketing buy and assessment links are read from the address", () {
    final plan = parsePortalIntent(Uri.parse("https://portal.onefitnessworkout.com/login?plan=semi-private-monthly-12&redirect=memberships"));
    expect(plan.planKey, "semi-private-monthly-12");
    expect(plan.freeAssessment, isFalse);

    final assessment = parsePortalIntent(Uri.parse("https://portal.onefitnessworkout.com/login?intent=free-assessment"));
    expect(assessment.freeAssessment, isTrue);
    expect(assessment.planKey, isNull);
  });

  test("a saved plan survives after the address is rewritten", () {
    savePortalIntent(const PortalIntent(planKey: "nutrition-program"));
    final restored = loadPortalIntent(Uri.parse("https://portal.onefitnessworkout.com/login"));
    expect(restored.planKey, "nutrition-program");
    clearPortalPlanIntent();
  });

  test("each marketing slug matches one live catalog plan", () {
    final plans = [
      const MembershipPlan(id: "m12", name: "12 Semi-Private Membership", kind: PlanKind.membership, maxSessions: 12, priceCents: 34800),
      const MembershipPlan(id: "n1", name: "Nutrition Program", kind: PlanKind.program, maxSessions: 0, priceCents: 3000),
      const MembershipPlan(id: "w1", name: "Personalized Program", kind: PlanKind.program, maxSessions: 0, priceCents: 7000),
    ];
    expect(resolveMarketingPlanId("semi-private-monthly-12", plans), "m12");
    expect(resolveMarketingPlanId("nutrition-program", plans), "n1");
    expect(resolveMarketingPlanId("personalized-workout-program", plans), "w1");
    expect(kMarketingPlanSlugs, hasLength(15));
  });
}
