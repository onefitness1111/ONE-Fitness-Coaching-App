import "../../data/models/booking.dart";
import "../../data/models/client_info.dart";
import "../../data/models/client_plan.dart";
import "../../data/models/membership_plan.dart";
import "../payments/cash_purchase.dart";
import "date_utils.dart";
import "membership_billing_period.dart";
import "membership_entries.dart";
import "membership_rollover.dart";

/// Session-accounting helpers ported from src/lib/helpers.js and
/// src/data/membershipPlans.js — trimmed to what the client dashboard needs.

/// Early and late cancels do not use a session. The spot goes back to the
/// client's balance and to their booking limit immediately. A late-cancel
/// fee, when there is one, is money — it is not part of this count.
const kGiveBackAttendanceStatuses = {"early-cancel", "late-cancel"};

/// A session is used up only when the client is checked in or marked as a
/// no-show. Booking it does not use it.
const kConsumingAttendanceStatuses = {"checked-in", "no-show"};

/// True when this attendance has used the session up.
bool sessionIsConsumed(String? attendance) =>
    kConsumingAttendanceStatuses.contains(attendance);

/// True when the booking still counts toward how many sessions the client
/// may have on the books at once. A future booking holds a spot but is not
/// used up. A check-in or no-show holds a spot too, because it has been used,
/// and it is counted once — never both as "booked" and as "used".
bool bookingOccupiesLimit(Booking b) =>
    !b.isPhysicalAssessment &&
    b.status != "cancelled" &&
    !kGiveBackAttendanceStatuses.contains(b.attendanceStatus);

/// Still sitting in the class. An early or late cancel frees the seat.
/// A no-show keeps it, because that session was used.
bool bookingHoldsSeat(Booking b) =>
    b.status != "cancelled" &&
    !kGiveBackAttendanceStatuses.contains(b.attendanceStatus);

/// Every membership or package the client currently holds, in the order
/// booking should draw on them: the recurring membership first (its sessions
/// reset monthly, so unused ones are lost), then packages oldest-first (a
/// lifetime balance keeps).
///
/// A client can hold one recurring membership plus any number of one-time
/// packages at the same time. `membershipPlanId` is only the subscription
/// slot — the one that cancel/freeze/change operate on — so reading it alone
/// misses every package bought alongside. Programs are deliberately not
/// here: they grant programming, not sessions (see isProgramKind).
List<MembershipPlan> heldAccessPlans(ClientInfo info, List<MembershipPlan> allPlans) {
  final byId = {for (final p in allPlans) p.id: p};
  final seen = <String>{};
  final held = <MembershipPlan>[];
  void add(String? id) {
    final p = id == null ? null : byId[id];
    if (p == null || isProgramKind(p.kind) || !seen.add(p.id)) return;
    held.add(p);
  }

  // Same gym day as membershipBoard. A device clock in UTC must not drop a
  // package that Access Hub still counts as open, or keep one the hub has
  // already closed.
  final today = isoTodayPacific();

  // The plan in the subscription slot, unless its own enrolment says it has
  // expired.
  //
  // This used to be added unconditionally, which meant an expiry date set on
  // the client's main plan did nothing at all — staff could give someone
  // access "until March" and they would keep booking indefinitely. The
  // enrolment list below was already checked; the slot was the hole.
  //
  // An ended package stays in history (status "ended") and must not keep
  // booking access. A cancelled row is still history and does not revoke a
  // plan the client holds with no active enrolment.
  final slotRows = info.plans.where((e) => e.planId == info.membershipPlanId).toList();
  // "ended" is the used-up close. "expired" is the calendar-end close.
  // Either one stops the slot from granting booking while the row stays
  // on the profile as history.
  final slotEnded = slotRows.isNotEmpty &&
      slotRows.every((e) => e.status == "ended" || e.status == "expired");
  final slotEnrolment = slotRows.where((e) => e.status == "active").toList();
  // Any still-open purchase of the slot plan keeps it bookable. Using only
  // the first active row dropped a package when an older purchase of the
  // same plan had already ended.
  final slotOpen = slotEnrolment.any(
    (e) => cashEnrollmentCovers(e, today) && (e.endsAt == null || today.compareTo(e.endsAt!) <= 0),
  );
  if (!slotEnded && (slotEnrolment.isEmpty || slotOpen)) {
    add(info.membershipPlanId);
  }

  // A plan the client switched away from keeps its remaining sessions until
  // the period they already paid for runs out (endsAt) — after that it's
  // spent, and only whatever rolled over lives on under the new plan.
  final enrolled = [
    ...info.plans.where((e) => e.status == "active" && cashEnrollmentCovers(e, today) && (e.endsAt == null || today.compareTo(e.endsAt!) <= 0)),
  ]..sort((a, b) => a.startDate.compareTo(b.startDate));
  for (final e in enrolled) {
    add(e.planId);
  }
  // Memberships ahead of packages, keeping start-date order within each —
  // a partition rather than a sort, because List.sort isn't stable.
  return [
    ...held.where((p) => p.kind == PlanKind.membership),
    ...held.where((p) => p.kind != PlanKind.membership),
  ];
}

/// One monthly program the client still holds. Programs grant programming,
/// not sessions, so they are listed separately from [heldAccessPlans].
class HeldProgram {
  const HeldProgram({
    required this.key,
    required this.entry,
    required this.plan,
  });

  final String key;
  final ClientPlanEnrollment entry;
  final MembershipPlan plan;
}

/// Active program enrollments, including one that is cancelled at period
/// end and still inside the paid month (`cancelsAt`).
List<HeldProgram> heldPrograms(ClientInfo info, List<MembershipPlan> allPlans) {
  final byId = {for (final p in allPlans) p.id: p};
  final today = isoToday();
  final held = <HeldProgram>[];
  for (var i = 0; i < info.plans.length; i++) {
    final entry = info.plans[i];
    final plan = byId[entry.planId];
    if (plan == null || !isProgramKind(plan.kind)) continue;
    if (entry.status != "active") continue;
    if (!cashEnrollmentCovers(entry, today)) continue;
    if (entry.endsAt != null && today.compareTo(entry.endsAt!) > 0) continue;
    held.add(HeldProgram(key: membershipEntryKey(entry, i), entry: entry, plan: plan));
  }
  return held;
}

/// Status line for a held monthly program.
String heldProgramStatusLine(HeldProgram held) {
  final cancelsAt = held.entry.cancelsAt;
  if (cancelsAt != null && cancelsAt.isNotEmpty) {
    return "Cancels on ${membershipDateLabel(cancelsAt)}";
  }
  return "Active";
}

/// The held plan a staff-made booking should be charged to, or null when
/// the client holds nothing that covers [sessionType].
///
/// Same preference as canBookOffering — membership before packages, first
/// with budget wins — but with one difference: staff can knowingly book a
/// client past their balance, so if every covering plan is spent, the first
/// covering plan is still returned and simply goes over. What must never
/// happen is the booking landing with no plan at all while the client does
/// hold one; that's a session silently not deducted.
String? planToChargeFor(
  ClientInfo info,
  String sessionType,
  List<Booking> bookings,
  List<MembershipPlan> allPlans,
) {
  final covering = heldAccessPlans(info, allPlans)
      .where((p) => sessionType == "large-group" || p.allowedTypes.contains(sessionType))
      .toList();
  if (covering.isEmpty) return null;
  final board = membershipBoard(info, allPlans, bookings);
  for (final membership in board.all) {
    if (!covering.any((plan) => plan.id == membership.plan.id)) continue;
    if (membership.leftToBook > 0) return membership.plan.id;
  }
  for (final p in covering) {
    if (sessionsTowardBookingLimit(info, p, bookings) < effectiveMaxSessions(info, p)) return p.id;
  }
  return covering.first.id;
}

/// True when this booking still belongs on the client's upcoming list.
/// Early and late cancels, and a coach-cancelled row, are already given back.
bool bookingIsStillScheduled(Booking b) =>
    b.status != "cancelled" && !kGiveBackAttendanceStatuses.contains(b.attendanceStatus);

/// The next session the client still has booked, skipping early and late
/// cancels. Null when nothing remains on or after [today].
Booking? nextScheduledBooking(List<Booking> bookings, String clientId, String today) {
  final upcoming = bookings
      .where((b) => b.clientId == clientId && b.date.compareTo(today) >= 0 && bookingIsStillScheduled(b))
      .toList()
    ..sort((a, b) => (a.date + a.slot.toString().padLeft(4, "0"))
        .compareTo(b.date + b.slot.toString().padLeft(4, "0")));
  return upcoming.isEmpty ? null : upcoming.first;
}

/// True when the client still has a session on [today] that was not
/// early- or late-cancelled.
bool clientHasSessionOn(List<Booking> bookings, String clientId, String today) =>
    bookings.any((b) => b.clientId == clientId && b.date == today && bookingIsStillScheduled(b));

/// The plan's own session count when staff set a different custom count.
/// Freeze holds and rolled-over sessions are not a custom count.
int? customCountAdjustedFrom(ClientInfo info, MembershipPlan plan) {
  final catalog = plan.maxSessions;
  if (catalog == null || catalog <= 0) return null;
  if (plan.kind == PlanKind.membership) {
    final enrollment = activeEnrollment(info, plan.id);
    if (enrollment != null && enrollment.holdActiveOn(isoTodayPacific())) return null;
  }
  if (!sessionOverrideIsSet(info, plan, membershipOverrideStamp(info, plan))) return null;
  if (effectiveMaxSessions(info, plan) == catalog) return null;
  return catalog;
}

/// Caption under the remaining-session number. When staff set a custom
/// count that differs from the plan, the plan's own number is named too.
String sessionsRemainingCaption({
  required int allowance,
  required MembershipPlan plan,
  String? freezeUntil,
  int? adjustedFrom,
}) {
  final unit = freezeUntil != null
      ? "until $freezeUntil"
      : (plan.kind == PlanKind.membership ? "this month" : "in package");
  final base = "of $allowance $unit";
  if (adjustedFrom != null && adjustedFrom > 0 && allowance != adjustedFrom) {
    return "$base (adjusted from $adjustedFrom)";
  }
  return base;
}

/// Compact extra-package row: remaining of the allowance, naming a custom count.
String extraPlanRemainingLine({
  required int left,
  required int allowance,
  required MembershipPlan plan,
  int? adjustedFrom,
}) {
  final unit = plan.kind == PlanKind.membership ? "this month" : "left";
  final adjusted = adjustedFrom != null && adjustedFrom > 0 && allowance != adjustedFrom
      ? " (adjusted from $adjustedFrom)"
      : "";
  return "$left of $allowance $unit$adjusted";
}

/// Bookings that belong to [plan] for this client. Only a row booked on
/// this plan counts. A booking, no-show, or check-in with no plan attached
/// does not count against any package or membership. Physical assessments
/// never count.
Iterable<Booking> _planBookings(ClientInfo info, MembershipPlan plan, List<Booking> bookings) {
  final mine = bookings.where((b) =>
      b.clientId == info.id &&
      !b.isPhysicalAssessment &&
      b.status != "cancelled" &&
      b.planId == plan.id &&
      !b.planId!.startsWith("single:"));
  if (plan.kind == PlanKind.package && info.packageEntryLoad == PackageEntryLoad.failed) {
    return const [];
  }
  if (plan.kind == PlanKind.package && info.packageEntryLoad == PackageEntryLoad.partial) {
    return mine;
  }
  if (plan.kind == PlanKind.package && info.packageEntryLoad == PackageEntryLoad.loaded) {
    final open = <({ClientPlanEnrollment entry, int index})>[
      for (var i = 0; i < info.plans.length; i++)
        if (info.plans[i].planId == plan.id && info.plans[i].status == "active")
          (entry: info.plans[i], index: i),
    ];
    return mine.where((b) {
      final stored = info.packageEntryByBooking[b.id];
      if (stored == null) return false;
      for (final row in open) {
        if (membershipEntryKey(row.entry, row.index) == stored) return true;
      }
      final parts = stored.split(":");
      if (parts.length >= 3 && parts.first == "legacy") {
        return open.where((row) => row.entry.startDate == parts[2]).length == 1;
      }
      return false;
    });
  }
  if (plan.kind == PlanKind.membership) {
    final today = isoTodayPacific();
    // After a freeze, sessions held from it are used from its end day until
    // the next billing day, and only bookings in that window count. Outside
    // it the paid-period count leaves those bookings out, so the normal
    // allowance starts fresh on the billing day. Same rule as
    // sessions_toward_booking_limit on the server.
    final enrollment = activeEnrollment(info, plan.id);
    if (enrollment != null && enrollment.holdActiveOn(today)) {
      return mine.where((b) => enrollment.inHoldWindow(b.date));
    }
    final period = membershipPeriodFor(info, enrollment, today: today);
    return mine.where((b) =>
        period.contains(b.date) && !(enrollment != null && enrollment.inHoldWindow(b.date)));
  }
  return mine;
}

/// Sessions used up this period: checked in or no-show only.
///
/// A booking does not reduce this. An early cancel or a late cancel does
/// not either — the session is back on the balance as soon as it is cancelled.
int sessionsUsedThisPeriod(ClientInfo info, MembershipPlan plan, List<Booking> bookings) =>
    _planBookings(info, plan, bookings).where((b) => sessionIsConsumed(b.attendanceStatus)).length;

/// How many sessions currently count against the booking limit: every
/// booking that is not an early or late cancel. Checked-in and no-show
/// count once here (they are used). A future booking counts once here and
/// not at all in [sessionsUsedThisPeriod].
int sessionsTowardBookingLimit(ClientInfo info, MembershipPlan plan, List<Booking> bookings) =>
    _planBookings(info, plan, bookings).where(bookingOccupiesLimit).length;

/// Sessions still on the balance — not yet checked in or marked no-show.
int sessionsRemainingBalance(ClientInfo info, MembershipPlan plan, List<Booking> bookings) {
  if (plan.kind == PlanKind.package && info.packageEntryLoad == PackageEntryLoad.failed) return 0;
  final max = effectiveMaxSessions(info, plan);
  return (max - sessionsUsedThisPeriod(info, plan, bookings)).clamp(0, max);
}

/// How many more sessions the client may book right now.
int sessionsLeftToBook(ClientInfo info, MembershipPlan plan, List<Booking> bookings) {
  if (plan.kind == PlanKind.package && info.packageEntryLoad == PackageEntryLoad.failed) return 0;
  final max = effectiveMaxSessions(info, plan);
  return (max - sessionsTowardBookingLimit(info, plan, bookings)).clamp(0, max);
}

/// Sessions this client can use on [plan] this month.
///
/// The number on the plan entry wins. The old client-wide override counts
/// only for the plan in the membership slot, and only until it has been
/// moved onto that plan. A membership override from an earlier month falls
/// back to the plan's own count. Sessions rolled into this month are added
/// on top and are not themselves an override.
int effectiveMaxSessions(ClientInfo info, MembershipPlan plan) {
  final today = isoTodayPacific();
  final enrollment = activeEnrollment(info, plan.id);
  final period = plan.kind == PlanKind.membership
      ? membershipPeriodFor(info, enrollment, today: today)
      : null;
  final month = period?.key ?? today.substring(0, 7);
  // Sessions held through a freeze replace the period count until the next
  // billing day. Rolled-over sessions for this period still count on top
  // and still expire with it.
  if (plan.kind == PlanKind.membership && enrollment != null && enrollment.holdActiveOn(today)) {
    final held = enrollment.heldSessions ?? 0;
    return (held < 0 ? 0 : held) + rolloverSessionsFor(info, plan);
  }
  return sessionAllowance(
    plan: plan,
    enrollment: enrollment,
    month: month,
    legacyOverride: info.sessionCountOverride,
    legacyMonth: info.sessionCountOverrideMonth,
    legacyApplies: info.membershipPlanId == plan.id,
    today: today,
    periodStart: period?.start,
  );
}

/// Sessions carried into THIS paid period from the previous period's
/// leftovers. Written when the period opens, so an unused carry-over never
/// compounds past the rollover limit. A legacy "YYYY-MM" stamp still counts
/// through the period that overlaps that month.
int rolloverSessionsFor(ClientInfo info, MembershipPlan plan) {
  if (plan.kind != PlanKind.membership) return 0;
  final today = isoTodayPacific();
  for (final e in info.plans) {
    if (e.planId != plan.id || e.status != "active") continue;
    final period = membershipPeriodFor(info, e, today: today);
    if (periodStampApplies(e.rolloverMonth, periodKey: period.key, today: today, periodStart: period.start)) {
      return e.rolloverSessions;
    }
  }
  return 0;
}

/// Period key used when saving a membership override. Packages keep a null
/// month so the override stays until it is cleared.
String membershipOverrideStamp(ClientInfo info, MembershipPlan plan) {
  if (plan.kind != PlanKind.membership) return isoTodayPacific().substring(0, 7);
  return membershipPeriodFor(info, activeEnrollment(info, plan.id)).key;
}

const _months = [
  "January", "February", "March", "April", "May", "June",
  "July", "August", "September", "October", "November", "December"
];

class TermRenewal {
  const TermRenewal({required this.renewsLabel, required this.termMonths});
  final String renewsLabel;
  final int termMonths;
}

/// Mirrors lib/helpers.js `termRenewal` — rolls forward in whole terms from
/// the plan start date until the term containing today, returning that
/// term's end (= next renewal) date.
TermRenewal? termRenewal(String startDateISO, int termMonths) {
  if (termMonths <= 0) return null;
  var end = DateTime.parse(startDateISO);
  final now = DateTime.parse(isoToday());
  while (!end.isAfter(now)) {
    end = DateTime(end.year, end.month + termMonths, end.day);
  }
  return TermRenewal(
    renewsLabel: "${_months[end.month - 1]} ${end.day}, ${end.year}",
    termMonths: termMonths,
  );
}

/// Whether [plan] is on sale on [today] (ISO yyyy-MM-dd).
///
/// A plan carries an optional sales window: `startDate` is the first day it
/// can be bought, `endDate` the last. Outside it the plan is hidden from the
/// Access Hub and refused by the purchase paths.
///
/// This is deliberately only about selling. Clients already holding the plan
/// keep their access, keep their session allowance and keep booking, and a
/// membership carries on renewing — closing a plan to new sales is a
/// merchandising decision, not a reason to cut off people who are paying.
/// Both ends are inclusive: a plan sold "until 31 Dec" is still on sale on
/// the 31st.
bool planOnSale(MembershipPlan plan, String today) {
  final from = (plan.startDate ?? "").trim();
  if (from.isNotEmpty && today.compareTo(from) < 0) return false;
  final until = (plan.endDate ?? "").trim();
  if (until.isNotEmpty && today.compareTo(until) > 0) return false;
  return true;
}

/// What a plan's session allowance is counted against — the two kinds mean
/// different things by the same number, and the editor used to just say
/// "Max sessions".
String sessionAllowanceLabel(PlanKind kind) =>
    kind == PlanKind.membership ? "Sessions per month" : "Sessions included";
