import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/supabase/supabase_service.dart";
import "package:onefitness/core/utils/membership_utils.dart";
import "package:onefitness/core/utils/package_expiry.dart";
import "package:onefitness/data/models/client_info.dart";
import "package:onefitness/data/models/client_plan.dart";
import "package:onefitness/data/models/membership_plan.dart";

const _package = MembershipPlan(
  id: "pkg-8",
  name: "8 Semi-Private Package",
  kind: PlanKind.package,
  maxSessions: 8,
  priceCents: 36000,
  allowedTypes: ["semi-private"],
);

const _membership = MembershipPlan(
  id: "mem-8",
  name: "8 Session Membership",
  kind: PlanKind.membership,
  maxSessions: 8,
  priceCents: 28000,
  allowedTypes: ["semi-private"],
);

ClientInfo _info(List<ClientPlanEnrollment> plans, {String? slot}) => ClientInfo(
      id: "client-1",
      name: "Test Client",
      membershipPlanId: slot,
      plans: plans,
    );

void main() {
  test("a package past its end date is expired and not bookable", () {
    final info = _info([
      const ClientPlanEnrollment(
        planId: "pkg-8",
        status: "active",
        startDate: "2026-11-19",
        endsAt: "2026-12-19",
      ),
    ], slot: "pkg-8");
    expect(heldAccessPlans(info, [_package]), isEmpty);
    final expired = latestExpiredPackage(info, [_package], today: "2026-12-28");
    expect(expired, isNotNull);
    expect(expiredPackageHeadline(expired!), "Your 8 Semi-Private Package expired on December 19, 2026.");
    expect(expiredPackagePrompt(expired), contains("Buy a new package"));
  });

  test("a package with expiration off and no end date stays open", () {
    final info = _info([
      const ClientPlanEnrollment(planId: "pkg-8", status: "active", startDate: "2026-12-07"),
    ], slot: "pkg-8");
    expect(latestExpiredPackage(info, [_package], today: "2026-12-28"), isNull);
    expect(heldAccessPlans(info, [_package]), isNotEmpty);
  });

  test("a recurring membership is not treated as an expired package", () {
    final info = _info([
      const ClientPlanEnrollment(
        planId: "mem-8",
        status: "active",
        startDate: "2026-11-21",
        endsAt: "2026-12-19",
      ),
    ], slot: "mem-8");
    expect(latestExpiredPackage(info, [_membership], today: "2026-12-28"), isNull);
  });

  test("a package renewed before expiry stays bookable", () {
    final info = _info([
      const ClientPlanEnrollment(
        planId: "pkg-8",
        status: "active",
        startDate: "2026-12-16",
        endsAt: "2028-01-10",
      ),
    ], slot: "pkg-8");
    expect(latestExpiredPackage(info, [_package], today: "2026-12-28"), isNull);
    expect(heldAccessPlans(info, [_package]), isNotEmpty);
  });

  test("an expired package with zero sessions left still asks the client to rebuy", () {
    final info = _info([
      const ClientPlanEnrollment(
        planId: "pkg-8",
        status: "expired",
        startDate: "2026-11-19",
        endsAt: "2026-12-19",
        sessionsRemainingAtExpiry: 0,
      ),
    ], slot: "pkg-8");
    expect(heldAccessPlans(info, [_package]), isEmpty);
    final expired = latestExpiredPackage(info, [_package], today: "2026-12-28");
    expect(expiredPackagePrompt(expired!), contains("0 sessions"));
  });

  test("the saved allowance from before expiry round-trips on the plan entry", () {
    const entry = ClientPlanEnrollment(
      planId: "pkg-8",
      status: "expired",
      startDate: "2026-11-19",
      endsAt: "2026-12-19",
      maxSessionsOverride: 0,
      sessionsRemainingAtExpiry: 7,
      maxSessionsOverrideBeforeExpiry: 8,
    );
    final back = SupabaseService.enrollmentFromJson(entry.toJson());
    expect(back.maxSessionsOverrideBeforeExpiry, 8);
    expect(back.sessionsRemainingAtExpiry, 7);
    expect(back.maxSessionsOverride, 0);
  });
}
