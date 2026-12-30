import "../../data/models/booking.dart";
import "../../data/models/client_info.dart";
import "../../data/models/client_plan.dart";
import "../../data/models/membership_plan.dart";
import "../payments/cash_purchase.dart";
import "date_utils.dart";
import "membership_billing_period.dart";
import "membership_rollover.dart";

/// One purchase the client still holds. Two purchases of the same plan are
/// two of these, each with its own sessions.
class HeldMembership {
  const HeldMembership({
    required this.key,
    required this.entry,
    required this.plan,
    required this.primary,
    required this.allowance,
    required this.used,
    required this.occupying,
    required this.bookingIds,
  });

  /// [ClientPlanEnrollment.entryId], or a key derived from the fields an
  /// older app still saves, so a row without an id stays addressable.
  final String key;
  final ClientPlanEnrollment entry;
  final MembershipPlan plan;
  final bool primary;

  /// Sessions this purchase includes right now.
  final int allowance;

  /// Checked in or marked no-show. A booking does not count, and neither
  /// does an early or late cancel — those give the session back.
  final int used;

  /// Bookings that still hold a spot, including ones not yet used.
  final int occupying;

  /// Bookings currently counted on this membership.
  final List<String> bookingIds;

  int get left => allowance <= 0 ? 0 : (allowance - used).clamp(0, allowance);

  int get leftToBook => allowance <= 0 ? 0 : (allowance - occupying).clamp(0, allowance);
}

class MembershipBoard {
  const MembershipBoard({required this.primary, required this.others});

  final HeldMembership? primary;

  /// Every other active membership, newest purchase first.
  final List<HeldMembership> others;

  List<HeldMembership> get all => [
        if (primary != null) primary!,
        ...others,
      ];
}

/// Canonical purchase key. Must match `package_entry_match_key` in SQL:
/// the entry id, otherwise `legacy:plan:start:index` with the start date
/// cut to 10 characters. Payment id is not part of the key.
String membershipEntryKey(ClientPlanEnrollment entry, int index) {
  final id = entry.entryId?.trim() ?? "";
  if (id.isNotEmpty) return id;
  final start = entry.startDate.length >= 10 ? entry.startDate.substring(0, 10) : entry.startDate;
  return "legacy:${entry.planId}:$start:$index";
}

/// Side-table id stored in `purchase_identities` for a row with no entry id.
/// Must match `purchase_fingerprint` and `sync_purchase_identities`.
String purchaseIdentityId(String clientId, ClientPlanEnrollment entry, int index) {
  final id = entry.entryId?.trim() ?? "";
  if (id.isNotEmpty) return id;
  final start = entry.startDate.length >= 10 ? entry.startDate.substring(0, 10) : entry.startDate;
  final payment = (entry.paymentIntentId ?? "").trim().isNotEmpty
      ? entry.paymentIntentId!.trim()
      : (entry.cashReceiptKey ?? "").trim().isNotEmpty
          ? entry.cashReceiptKey!.trim()
          : (entry.subscriptionId ?? "").trim();
  return "sid:$clientId:${entry.planId}|$start|$payment|$index";
}

/// Key the deployed cancel functions already resolve. Legacy rows include
/// the payment id, which those functions still require.
String membershipCancelKey(ClientPlanEnrollment entry, int index) {
  final id = entry.entryId?.trim() ?? "";
  if (id.isNotEmpty) return id;
  final payment = entry.paymentIntentId ?? entry.cashReceiptKey ?? "";
  return "legacy:${entry.planId}:${entry.startDate}:$payment:$index";
}

/// Turn a board key into the cancel key both old and new functions accept.
String? membershipCancelWireKey(List<ClientPlanEnrollment> plans, String? boardKey) {
  if (boardKey == null || boardKey.isEmpty) return boardKey;
  for (var i = 0; i < plans.length; i++) {
    if (membershipEntryKey(plans[i], i) == boardKey || membershipCancelKey(plans[i], i) == boardKey) {
      return membershipCancelKey(plans[i], i);
    }
  }
  return boardKey;
}

bool _accessPlan(MembershipPlan? plan) => plan != null && !isProgramKind(plan.kind);

bool _openOn(ClientPlanEnrollment entry, String today) =>
    entry.status == "active" &&
    cashEnrollmentCovers(entry, today) &&
    (entry.endsAt == null || today.compareTo(entry.endsAt!) <= 0);

/// Active memberships and packages, primary first. Programs are not here:
/// they do not grant sessions.
MembershipBoard membershipBoard(
  ClientInfo info,
  List<MembershipPlan> catalog,
  List<Booking> bookings,
) {
  final byId = {for (final plan in catalog) plan.id: plan};
  final today = isoTodayPacific();
  final open = <({ClientPlanEnrollment entry, MembershipPlan plan, String key, int index})>[];
  for (var i = 0; i < info.plans.length; i++) {
    final entry = info.plans[i];
    final plan = byId[entry.planId];
    if (!_accessPlan(plan) || !_openOn(entry, today)) continue;
    open.add((entry: entry, plan: plan!, key: membershipEntryKey(entry, i), index: i));
  }
  if (open.isEmpty) return const MembershipBoard(primary: null, others: []);

  final marked = open.where((row) => row.entry.primary).toList();
  var primaryIndex = marked.isNotEmpty ? open.indexOf(marked.first) : -1;
  if (primaryIndex < 0) {
    final slot = open.where((row) => row.entry.planId == info.membershipPlanId).toList();
    if (slot.length == 1) {
      primaryIndex = open.indexOf(slot.first);
    } else {
      open.sort((a, b) {
        final byDate = a.entry.startDate.compareTo(b.entry.startDate);
        if (byDate != 0) return byDate;
        return a.index.compareTo(b.index);
      });
      primaryIndex = 0;
    }
  }

  final primaryRow = open[primaryIndex];
  final rest = [
    for (var i = 0; i < open.length; i++)
      if (i != primaryIndex) open[i],
  ]..sort((a, b) {
      final byDate = b.entry.startDate.compareTo(a.entry.startDate);
      if (byDate != 0) return byDate;
      return b.index.compareTo(a.index);
    });

  final counts = _assignBookings(
    rows: [primaryRow, ...rest],
    primaryKey: primaryRow.key,
    info: info,
    bookings: bookings,
  );

  HeldMembership view(({ClientPlanEnrollment entry, MembershipPlan plan, String key, int index}) row) {
    final count = counts[row.key]!;
    final failedPackage = row.plan.kind == PlanKind.package && info.packageEntryLoad == PackageEntryLoad.failed;
    return HeldMembership(
      key: row.key,
      entry: row.entry,
      plan: row.plan,
      primary: row.key == primaryRow.key,
      allowance: failedPackage ? 0 : count.allowance,
      used: failedPackage ? 0 : count.used,
      occupying: failedPackage ? 0 : count.occupying,
      bookingIds: failedPackage ? const [] : count.ids.toList(),
    );
  }

  return MembershipBoard(
    primary: view(primaryRow),
    others: [for (final row in rest) view(row)],
  );
}

class _Count {
  _Count({required this.allowance});
  final int allowance;
  int used = 0;
  int occupying = 0;
  final ids = <String>{};
}

Map<String, _Count> _assignBookings({
  required List<({ClientPlanEnrollment entry, MembershipPlan plan, String key, int index})> rows,
  required String primaryKey,
  required ClientInfo info,
  required List<Booking> bookings,
}) {
  final counts = <String, _Count>{};
  for (final row in rows) {
    counts[row.key] = _Count(allowance: _allowance(info, row.plan, row.entry));
  }
  final claimed = <String, String>{};
  for (final row in rows) {
    for (final id in row.entry.bookedIds) {
      if (id.isEmpty || claimed.containsKey(id)) continue;
      claimed[id] = row.key;
    }
  }

  final byPlan = <String, List<({ClientPlanEnrollment entry, MembershipPlan plan, String key, int index})>>{};
  for (final row in rows) {
    byPlan.putIfAbsent(row.plan.id, () => []).add(row);
  }

  final relevant = bookings.where((booking) {
    if (booking.clientId != info.id || booking.isPhysicalAssessment) return false;
    if (booking.status == "cancelled") return false;
    if (booking.attendanceStatus == "early-cancel" || booking.attendanceStatus == "late-cancel") return false;
    final planId = booking.planId;
    if (planId == null || planId.startsWith("single:")) return false;
    return byPlan.containsKey(planId);
  }).toList()
    ..sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      final bySlot = a.slot.compareTo(b.slot);
      if (bySlot != 0) return bySlot;
      return a.id.compareTo(b.id);
    });

  for (final booking in relevant) {
    final group = byPlan[booking.planId]!;
    if (group.first.plan.kind == PlanKind.membership) {
      final inPeriod = group.any((row) {
        if (row.entry.holdActiveOn(isoTodayPacific())) return row.entry.inHoldWindow(booking.date);
        final period = membershipPeriodFor(info, row.entry);
        return period.contains(booking.date) && !row.entry.inHoldWindow(booking.date);
      });
      if (!inPeriod) continue;
    }
    final stored = group.first.plan.kind == PlanKind.package
        ? info.packageEntryByBooking[booking.id]
        : null;
    if (group.first.plan.kind == PlanKind.package && info.packageEntryLoad == PackageEntryLoad.failed) {
      continue;
    }
    if (group.first.plan.kind == PlanKind.package && info.packageEntryLoad == PackageEntryLoad.partial) {
      final sticky = claimed[booking.id];
      final key = sticky ?? _pickKey(group, counts, primaryKey, booking.date);
      final count = counts[key];
      if (count == null) continue;
      count.ids.add(booking.id);
      count.occupying += 1;
      if (booking.attendanceStatus == "checked-in" || booking.attendanceStatus == "no-show") count.used += 1;
      continue;
    }
    if (group.first.plan.kind == PlanKind.package && info.packageEntryLoad == PackageEntryLoad.loaded) {
      final matched = stored == null ? null : _packageCountKey(group, stored);
      if (matched == null) continue;
      final count = counts[matched]!;
      count.ids.add(booking.id);
      count.occupying += 1;
      if (booking.attendanceStatus == "checked-in" || booking.attendanceStatus == "no-show") count.used += 1;
      continue;
    }
    final sticky = claimed[booking.id];
    final key = sticky ?? _pickKey(group, counts, primaryKey, booking.date);
    final count = counts[key];
    if (count == null) continue;
    count.ids.add(booking.id);
    count.occupying += 1;
    if (booking.attendanceStatus == "checked-in" || booking.attendanceStatus == "no-show") count.used += 1;
  }
  return counts;
}

/// Match the canonical purchase key. If an earlier row was removed and the
/// index moved, match the one open purchase with the same plan and start.
String? _packageCountKey(
  List<({ClientPlanEnrollment entry, MembershipPlan plan, String key, int index})> group,
  String stored,
) {
  for (final row in group) {
    if (row.key == stored) return row.key;
  }
  final parts = stored.split(":");
  if (parts.length >= 3 && parts.first == "legacy") {
    final start = parts[2];
    final same = group.where((row) => row.entry.startDate == start).toList();
    if (same.length == 1) return same.first.key;
  }
  return null;
}

String _pickKey(
  List<({ClientPlanEnrollment entry, MembershipPlan plan, String key, int index})> group,
  Map<String, _Count> counts,
  String primaryKey,
  String date,
) {
  bool started(({ClientPlanEnrollment entry, MembershipPlan plan, String key, int index}) row) {
    final start = row.entry.startDate;
    return start.isEmpty || start.compareTo(date) <= 0;
  }

  // Package ownership comes from package_booking_entries when that map is loaded.

  bool room(String key) {
    final count = counts[key]!;
    return count.occupying < count.allowance;
  }

  final startedRows = group.where(started).toList();
  final pool = startedRows.isEmpty ? group : startedRows;
  for (final row in pool) {
    if (row.key == primaryKey && room(row.key)) return row.key;
  }
  final oldest = [...pool]..sort((a, b) {
      final byDate = a.entry.startDate.compareTo(b.entry.startDate);
      if (byDate != 0) return byDate;
      return a.index.compareTo(b.index);
    });
  for (final row in oldest) {
    if (room(row.key)) return row.key;
  }
  for (final row in pool) {
    if (row.key == primaryKey) return row.key;
  }
  return oldest.first.key;
}

int _allowance(ClientInfo info, MembershipPlan plan, ClientPlanEnrollment entry) {
  final today = isoTodayPacific();
  final period = plan.kind == PlanKind.membership ? membershipPeriodFor(info, entry, today: today) : null;
  final month = period?.key ?? today.substring(0, 7);
  if (plan.kind == PlanKind.membership && entry.holdActiveOn(today)) {
    final held = entry.heldSessions ?? 0;
    final rolled = periodStampApplies(entry.rolloverMonth, periodKey: month, today: today, periodStart: period?.start)
        ? (entry.rolloverSessions < 0 ? 0 : entry.rolloverSessions)
        : 0;
    return (held < 0 ? 0 : held) + rolled;
  }
  final onlyOne = info.plans.where((other) => other.planId == plan.id && other.status == "active").length <= 1;
  return sessionAllowance(
    plan: plan,
    enrollment: entry,
    month: month,
    legacyOverride: info.sessionCountOverride,
    legacyMonth: info.sessionCountOverrideMonth,
    legacyApplies: onlyOne && info.membershipPlanId == plan.id,
    today: today,
    periodStart: period?.start,
  );
}

/// True when any active membership still has a session the client may book.
bool anyMembershipHasSessions(MembershipBoard board) =>
    board.all.any((membership) => membership.leftToBook > 0);

/// Move [key] to the top. Sessions already counted stay on the membership
/// they were counted against.
List<ClientPlanEnrollment> withPrimaryMembership(
  ClientInfo info,
  List<MembershipPlan> catalog,
  List<Booking> bookings,
  String key,
) {
  final board = membershipBoard(info, catalog, bookings);
  final chosen = board.all.where((membership) => membership.key == key).toList();
  if (chosen.isEmpty || chosen.first.primary) return info.plans;
  return [
    for (var i = 0; i < info.plans.length; i++)
      if (membershipEntryKey(info.plans[i], i) == key)
        info.plans[i].copyWith(primary: true)
      else if (_openOn(info.plans[i], isoToday()) && _accessPlan(catalog.where((plan) => plan.id == info.plans[i].planId).firstOrNull))
        info.plans[i].copyWith(primary: false)
      else
        info.plans[i],
  ];
}

/// Cancel only the membership [key]. When that was the primary and another
/// active membership remains, the next one (newest first, the top of Other
/// memberships) becomes primary.
({List<ClientPlanEnrollment> plans, String? nextPlanId, bool clearedSlot}) cancelMembershipEntry(
  ClientInfo info,
  List<MembershipPlan> catalog,
  String key, {
  String? cancelsAt,
}) {
  final today = isoToday();
  final byId = {for (final plan in catalog) plan.id: plan};
  var matched = false;
  final next = <ClientPlanEnrollment>[];
  for (var i = 0; i < info.plans.length; i++) {
    final entry = info.plans[i];
    if (membershipEntryKey(entry, i) != key) {
      next.add(entry);
      continue;
    }
    matched = true;
    if (cancelsAt != null && cancelsAt.isNotEmpty) {
      next.add(entry.copyWith(cancelsAt: cancelsAt, primary: false));
    } else {
      next.add(entry.copyWith(status: "cancelled", primary: false));
    }
  }
  if (!matched) return (plans: info.plans, nextPlanId: info.membershipPlanId, clearedSlot: false);

  final open = <int>[];
  for (var i = 0; i < next.length; i++) {
    final entry = next[i];
    final plan = byId[entry.planId];
    if (_accessPlan(plan) && _openOn(entry, today) && entry.cancelsAt == null) open.add(i);
  }
  final stillMarked = open.where((i) => next[i].primary).toList();
  if (stillMarked.isEmpty && open.isNotEmpty) {
    open.sort((a, b) => next[b].startDate.compareTo(next[a].startDate));
    final promote = open.first;
    next[promote] = next[promote].copyWith(primary: true);
    return (plans: next, nextPlanId: next[promote].planId, clearedSlot: false);
  }
  if (open.isEmpty) return (plans: next, nextPlanId: null, clearedSlot: true);
  return (plans: next, nextPlanId: info.membershipPlanId, clearedSlot: false);
}

/// "Dec 10, 2026".
String membershipDateLabel(String iso) {
  if (iso.length < 10) return iso;
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  return "${months[d.month - 1]} ${d.day}, ${d.year}";
}

/// Purchased when a payment is on the entry. Otherwise it was added by hand.
String membershipWhenLine(ClientPlanEnrollment entry) {
  final date = membershipDateLabel(entry.startDate);
  if (date.isEmpty) return "";
  final paid = (entry.paymentIntentId ?? "").isNotEmpty ||
      entry.paymentMethod == "cash" ||
      (entry.cashReceiptKey ?? "").isNotEmpty;
  return paid ? "Purchased $date" : "Started $date";
}

String sessionsLeftLine(HeldMembership membership) => "${membership.left} of ${membership.allowance} left";

String sessionsUsedNote(HeldMembership membership) {
  final n = membership.used;
  final checked = n == 1 ? "1 checked in" : "$n checked in";
  return "$checked. Sessions drop when a client checks in or is a no-show.";
}
