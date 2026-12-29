import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/utils/booking_utils.dart";
import "package:onefitness/core/utils/membership_utils.dart";
import "package:onefitness/data/models/booking.dart";
import "package:onefitness/data/models/client_info.dart";
import "package:onefitness/data/models/client_plan.dart";
import "package:onefitness/data/models/client_record.dart";
import "package:onefitness/data/models/intake_schema.dart";
import "package:onefitness/data/models/membership_plan.dart";

const _package = MembershipPlan(
  id: "pkg-8",
  name: "8 Semi-Private Package",
  kind: PlanKind.package,
  maxSessions: 8,
  priceCents: 36000,
  allowedTypes: ["semi-private", "outdoor-session", "intake", "large-group"],
);

ClientInfo _client({String? endsAt}) => ClientInfo(
      id: "client-1",
      name: "Test Client",
      membershipPlanId: "pkg-8",
      plans: [
        ClientPlanEnrollment(
          planId: "pkg-8",
          status: "active",
          startDate: "2026-12-01",
          endsAt: endsAt,
        ),
      ],
    );

void main() {
  test("an owned 8-session package with sessions left is bookable", () {
    final info = _client();
    final held = heldAccessPlans(info, [_package]);
    expect(held, hasLength(1));
    expect(sessionsRemainingBalance(info, held.first, [
      Booking(
        id: "b1",
        clientId: "client-1",
        trainerId: "coach",
        date: "2026-12-10",
        slot: 600,
        sessionType: "semi-private",
        discipline: "personal-training",
        attendanceStatus: "checked-in",
        planId: "pkg-8",
      ),
    ]), 7);

    final day = DateTime.now().add(const Duration(days: 3));
    final iso = "${day.year.toString().padLeft(4, "0")}-${day.month.toString().padLeft(2, "0")}-${day.day.toString().padLeft(2, "0")}";
    final check = canBookOffering(
      info,
      "semi-private",
      const [],
      iso,
      600,
      held,
      record: ClientRecord(
        id: "client-1",
        intake: {"physical": IntakeRecord(completed: true)},
      ),
    );
    expect(check.ok, isTrue);
    expect(check.reason, isNot("no-membership"));
  });

  test("an ended package is not treated as a missing purchase", () {
    final held = heldAccessPlans(_client(endsAt: "2020-01-01"), [_package]);
    expect(held, isEmpty);
  });

  test("semi-private package does not cover one-on-one personal training", () {
    final day = DateTime.now().add(const Duration(days: 3));
    final iso = "${day.year.toString().padLeft(4, "0")}-${day.month.toString().padLeft(2, "0")}-${day.day.toString().padLeft(2, "0")}";
    final check = canBookOffering(
      _client(),
      "one-on-one",
      const [],
      iso,
      600,
      [_package],
      record: ClientRecord(
        id: "client-1",
        intake: {"physical": IntakeRecord(completed: true)},
      ),
    );
    expect(check.ok, isFalse);
    expect(check.reason, "wrong-type");
  });

  test("assessment gate does not ask the client to repurchase", () {
    final day = DateTime.now().add(const Duration(days: 3));
    final iso = "${day.year.toString().padLeft(4, "0")}-${day.month.toString().padLeft(2, "0")}-${day.day.toString().padLeft(2, "0")}";
    final check = canBookOffering(
      _client(),
      "semi-private",
      const [],
      iso,
      600,
      [_package],
      record: const ClientRecord(id: "client-1"),
    );
    expect(check.ok, isFalse);
    expect(check.reason, "assessment-required");
    expect(check.msg, contains("assessment"));
    expect(check.msg, contains("still buy a membership"));
    expect(check.noMembership, isFalse);
  });
}
