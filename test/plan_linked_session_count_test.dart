import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/utils/membership_entries.dart";
import "package:onefitness/core/utils/membership_utils.dart";
import "package:onefitness/data/models/booking.dart";
import "package:onefitness/data/models/client_info.dart";
import "package:onefitness/data/models/client_plan.dart";
import "package:onefitness/data/models/membership_plan.dart";

const _package = MembershipPlan(
  id: "pack",
  name: "8 pack",
  kind: PlanKind.package,
  maxSessions: 8,
  allowedTypes: ["semi-private"],
);

const _fifty = MembershipPlan(
  id: "fifty",
  name: "50 pack",
  kind: PlanKind.package,
  maxSessions: 50,
  allowedTypes: ["semi-private"],
);

ClientInfo _client({
  String id = "c1",
  String planId = "pack",
  String start = "2026-12-01",
  int? override,
  List<ClientPlanEnrollment>? plans,
}) =>
    ClientInfo(
      id: id,
      name: "Test",
      membershipPlanId: planId,
      plans: plans ??
          [
            ClientPlanEnrollment(
              planId: planId,
              status: "active",
              startDate: start,
              maxSessionsOverride: override,
            ),
          ],
    );

Booking _book(
  String id, {
  String clientId = "c1",
  String date = "2026-12-10",
  String? attendance,
  String? planId = "pack",
  bool assessment = false,
  String status = "confirmed",
  String sessionType = "semi-private",
}) =>
    Booking(
      id: id,
      clientId: clientId,
      trainerId: "t1",
      date: date,
      slot: 540,
      sessionType: sessionType,
      discipline: "strength",
      planId: planId,
      attendanceStatus: attendance,
      isPhysicalAssessment: assessment,
      status: status,
    );

/// Same remaining-session rule as public.sessions_consumed for a package:
/// only checked-in or no-show rows booked on that plan, never an unlinked
/// row, a physical assessment, or an early/late cancel.
int dbSessionsConsumed(String clientId, String planId, List<Booking> bookings) =>
    bookings
        .where((b) =>
            b.clientId == clientId &&
            b.status != "cancelled" &&
            !b.isPhysicalAssessment &&
            (b.attendanceStatus == "checked-in" || b.attendanceStatus == "no-show") &&
            b.planId == planId &&
            !(b.planId ?? "").startsWith("single:"))
        .length;

int dbSessionsLeft(ClientInfo info, MembershipPlan plan, List<Booking> bookings) {
  final max = effectiveMaxSessions(info, plan);
  return (max - dbSessionsConsumed(info.id, plan.id, bookings)).clamp(0, max);
}

void main() {
  test("an unlinked no-show does not count against the package", () {
    final info = _client(start: "2026-12-01");
    final bookings = [
      _book("pre", date: "2026-11-04", attendance: "no-show", planId: null),
      _book("used", attendance: "checked-in"),
    ];
    expect(sessionsUsedThisPeriod(info, _package, bookings), 1);
    expect(sessionsRemainingBalance(info, _package, bookings), 7);
    expect(membershipBoard(info, [_package], bookings).primary?.left, 7);
    expect(dbSessionsLeft(info, _package, bookings), 7);
    expect(sessionsRemainingBalance(info, _package, bookings), dbSessionsLeft(info, _package, bookings));
  });

  test("a pre-start unlinked no-show leaves the live example at 8 remaining", () {
    final info = _client(id: "c3d526a2", start: "2026-12-01");
    final bookings = [
      _book("nov4", clientId: "c3d526a2", date: "2026-11-04", attendance: "no-show", planId: null),
    ];
    expect(sessionsRemainingBalance(info, _package, bookings), 8);
    expect(membershipBoard(info, [_package], bookings).primary?.left, 8);
    expect(dbSessionsLeft(info, _package, bookings), 8);
  });

  test("a 50-session package stays at 50 when the only visit is unlinked", () {
    final info = _client(id: "50ef9c58", planId: "fifty");
    final bookings = [
      _book("orphan", clientId: "50ef9c58", attendance: "checked-in", planId: null),
    ];
    expect(sessionsRemainingBalance(info, _fifty, bookings), 50);
    expect(membershipBoard(info, [_fifty], bookings).primary?.left, 50);
    expect(dbSessionsLeft(info, _fifty, bookings), 50);
  });

  test("a checked-in physical assessment with no plan does not count", () {
    final info = _client();
    final bookings = [
      _book("assess", attendance: "checked-in", planId: null, assessment: true),
    ];
    expect(sessionsUsedThisPeriod(info, _package, bookings), 0);
    expect(sessionsRemainingBalance(info, _package, bookings), 8);
    expect(membershipBoard(info, [_package], bookings).primary?.used, 0);
    expect(dbSessionsLeft(info, _package, bookings), 8);
  });

  test("a custom count of 6 with 5 used stays at 1 left", () {
    final info = _client(override: 6);
    final bookings = [
      for (var i = 0; i < 5; i++) _book("u$i", attendance: "checked-in"),
      _book("orphan", date: "2026-11-04", attendance: "no-show", planId: null),
    ];
    expect(effectiveMaxSessions(info, _package), 6);
    expect(sessionsUsedThisPeriod(info, _package, bookings), 5);
    expect(sessionsRemainingBalance(info, _package, bookings), 1);
    expect(membershipBoard(info, [_package], bookings).primary?.left, 1);
    expect(dbSessionsLeft(info, _package, bookings), 1);
    expect(
      sessionsRemainingCaption(
        allowance: 6,
        plan: _package,
        adjustedFrom: customCountAdjustedFrom(info, _package),
      ),
      "of 6 in package (adjusted from 8)",
    );
  });

  test("early and late cancels on the package do not consume; no-shows do", () {
    final info = _client();
    final bookings = [
      _book("early", attendance: "early-cancel"),
      _book("late", attendance: "late-cancel"),
      _book("miss", attendance: "no-show"),
      _book("in", attendance: "checked-in"),
    ];
    expect(sessionsUsedThisPeriod(info, _package, bookings), 2);
    expect(sessionsRemainingBalance(info, _package, bookings), 6);
    expect(membershipBoard(info, [_package], bookings).primary?.left, 6);
    expect(dbSessionsLeft(info, _package, bookings), 6);
  });

  test("duplicate purchases of the same package ignore unlinked visits", () {
    final info = _client(plans: const [
      ClientPlanEnrollment(
        planId: "pack",
        status: "active",
        startDate: "2026-12-10",
        entryId: "dec10",
        primary: true,
        maxSessionsOverride: 8,
      ),
      ClientPlanEnrollment(
        planId: "pack",
        status: "active",
        startDate: "2026-12-16",
        entryId: "dec16",
        maxSessionsOverride: 8,
      ),
    ]);
    final bookings = [
      _book("a", date: "2026-12-10", attendance: "checked-in"),
      _book("orphan", date: "2026-11-04", attendance: "no-show", planId: null),
    ];
    final board = membershipBoard(info, [_package], bookings);
    expect(board.primary?.left, 7);
    expect(board.others.single.left, 8);
    expect(board.primary!.left + board.others.single.left, 15);
    expect(sessionsUsedThisPeriod(info, _package, bookings), 1);
    expect(dbSessionsConsumed(info.id, "pack", bookings), 1);
  });

  test("dashboard next session and lifting-day skip early and late cancels", () {
    const today = "2026-12-29";
    final cancelledToday = _book("late", date: today, attendance: "late-cancel");
    final later = _book("next", date: "2026-12-30");
    expect(clientHasSessionOn([cancelledToday], "c1", today), isFalse);
    expect(nextScheduledBooking([cancelledToday, later], "c1", today)?.id, "next");
    expect(nextScheduledBooking([_book("early", date: today, attendance: "early-cancel")], "c1", today), isNull);
    expect(clientHasSessionOn([_book("keep", date: today)], "c1", today), isTrue);
  });
}
