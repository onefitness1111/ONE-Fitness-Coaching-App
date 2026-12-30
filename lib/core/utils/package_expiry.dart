import "../../data/models/client_info.dart";
import "../../data/models/client_plan.dart";
import "../../data/models/membership_plan.dart";
import "date_utils.dart";
import "membership_entries.dart";
import "membership_rollover.dart";

/// A package whose calendar end date has passed, or that the expiry job
/// has already marked expired. Memberships are never included: they renew
/// instead of expiring on a package end date.
class ExpiredPackage {
  const ExpiredPackage({
    required this.plan,
    required this.enrollment,
    required this.expiredOn,
    required this.sessionsRemaining,
  });

  final MembershipPlan plan;
  final ClientPlanEnrollment enrollment;
  final String expiredOn;
  final int? sessionsRemaining;
}

bool enrollmentCalendarExpired(ClientPlanEnrollment entry, String today) {
  final ends = entry.endsAt?.trim() ?? "";
  if (ends.length < 10) return false;
  return today.compareTo(ends.substring(0, 10)) > 0;
}

bool enrollmentIsExpiredPackage(ClientPlanEnrollment entry, MembershipPlan? plan, String today) {
  if (plan == null || plan.kind != PlanKind.package) return false;
  if (entry.status == "expired") return true;
  if (entry.status != "active") return false;
  return enrollmentCalendarExpired(entry, today);
}

/// The most recently ended package the client can no longer use.
ExpiredPackage? latestExpiredPackage(
  ClientInfo info,
  List<MembershipPlan> plans, {
  String? today,
}) {
  final day = today ?? isoTodayPacific();
  final byId = {for (final plan in plans) plan.id: plan};
  ExpiredPackage? latest;
  for (final entry in info.plans) {
    final plan = byId[entry.planId];
    if (!enrollmentIsExpiredPackage(entry, plan, day)) continue;
    final expiredOn = (entry.endsAt ?? "").trim();
    final notice = ExpiredPackage(
      plan: plan!,
      enrollment: entry,
      expiredOn: expiredOn.length >= 10 ? expiredOn.substring(0, 10) : day,
      sessionsRemaining: entry.sessionsRemainingAtExpiry,
    );
    if (latest == null || notice.expiredOn.compareTo(latest.expiredOn) >= 0) {
      latest = notice;
    }
  }
  return latest;
}

String expiredPackageHeadline(ExpiredPackage expired) {
  final date = membershipDateLabelSafe(expired.expiredOn);
  return "Your ${expired.plan.name} expired on $date.";
}

String expiredPackagePrompt(ExpiredPackage expired) {
  final left = expired.sessionsRemaining;
  final leftLine = left == null
      ? "Sessions left on that package can no longer be used."
      : left == 1
          ? "1 session was still left, and it can no longer be used."
          : "$left sessions were still left, and they can no longer be used.";
  return "$leftLine Buy a new package to keep booking.";
}

String membershipDateLabelSafe(String iso) {
  final parsed = DateTime.tryParse(iso);
  if (parsed == null) return iso;
  const months = [
    "January", "February", "March", "April", "May", "June",
    "July", "August", "September", "October", "November", "December",
  ];
  return "${months[parsed.month - 1]} ${parsed.day}, ${parsed.year}";
}

/// Calendar day as UTC midnight so day counts ignore clock time and DST.
DateTime? packageCalendarDay(String? iso) {
  final raw = (iso ?? "").trim();
  if (raw.length < 10) return null;
  final year = int.tryParse(raw.substring(0, 4));
  final month = int.tryParse(raw.substring(5, 7));
  final day = int.tryParse(raw.substring(8, 10));
  if (year == null || month == null || day == null) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  return DateTime.utc(year, month, day);
}

/// Whole calendar days from [today] until [endsAt]. 0 is the last usable day.
int? packageDaysUntilEnd(String today, String? endsAt) {
  final start = packageCalendarDay(today);
  final end = packageCalendarDay(endsAt);
  if (start == null || end == null) return null;
  return end.difference(start).inDays;
}

/// "Jun 2, 2027".
String packageEndDateLabel(String iso) => membershipDateLabel(iso);

/// "Ends Jun 2, 2027 · 36 sessions left".
String packageEndsLine({required String endsAt, required int sessionsLeft}) {
  final date = packageEndDateLabel(endsAt);
  final word = sessionsLeft == 1 ? "session" : "sessions";
  return "Ends $date · $sessionsLeft $word left";
}

/// Active package end date, or null when this enrollment has none.
String? activePackageEndsAt(ClientInfo info, MembershipPlan plan) {
  if (plan.kind != PlanKind.package) return null;
  final entry = activeEnrollment(info, plan.id);
  final ends = entry?.endsAt?.trim() ?? "";
  if (ends.length < 10) return null;
  return ends.substring(0, 10);
}

/// The date the picker opens on. A saved end date stays. With none saved,
/// the calendar opens on today — never a silent today-plus-30.
DateTime packageEndPickerInitialDate({String? currentEndsAt, DateTime? now}) {
  final saved = packageCalendarDay(currentEndsAt);
  if (saved != null) return DateTime(saved.year, saved.month, saved.day);
  final wall = pacificWallNow(now);
  return DateTime(wall.year, wall.month, wall.day);
}

enum PackageExpiryWarningKind { sevenDay, oneDay, dayOf }

/// Which pre-expiry warning is due today, if any. Packages with no end
/// date, 0 sessions left, or that have already ended are skipped.
PackageExpiryWarningKind? packageExpiryWarningKind({
  required String today,
  required String? endsAt,
  required int sessionsLeft,
  String status = "active",
}) {
  if (status != "active") return null;
  if (sessionsLeft <= 0) return null;
  final days = packageDaysUntilEnd(today, endsAt);
  if (days == null) return null;
  if (days == 7) return PackageExpiryWarningKind.sevenDay;
  if (days == 1) return PackageExpiryWarningKind.oneDay;
  if (days == 0) return PackageExpiryWarningKind.dayOf;
  return null;
}

String packageExpiryWarningKindKey(PackageExpiryWarningKind kind) {
  switch (kind) {
    case PackageExpiryWarningKind.sevenDay:
      return "7d";
    case PackageExpiryWarningKind.oneDay:
      return "1d";
    case PackageExpiryWarningKind.dayOf:
      return "day_of";
  }
}

String packageExpiryWarningTitle(PackageExpiryWarningKind kind) {
  switch (kind) {
    case PackageExpiryWarningKind.sevenDay:
      return "Package ends in 7 days";
    case PackageExpiryWarningKind.oneDay:
      return "Package ends tomorrow";
    case PackageExpiryWarningKind.dayOf:
      return "Package ends today";
  }
}

String packageExpiryWarningBody({
  required PackageExpiryWarningKind kind,
  required String planName,
  required String endsAt,
  required int sessionsLeft,
}) {
  final name = planName.trim().isEmpty ? "package" : planName.trim();
  final date = membershipDateLabelSafe(endsAt);
  final n = sessionsLeft < 0 ? 0 : sessionsLeft;
  final word = n == 1 ? "session" : "sessions";
  switch (kind) {
    case PackageExpiryWarningKind.sevenDay:
      return "Your $name ends on $date. You have $n $word left. Use them before then, or renew if you'd like to keep going.";
    case PackageExpiryWarningKind.oneDay:
      return "Your $name ends tomorrow, $date. You have $n $word left. Book one if you can, or renew to keep going.";
    case PackageExpiryWarningKind.dayOf:
      return "Your $name ends today. You have $n $word left. Use them today, or renew to keep booking.";
  }
}

/// One in-app warning the client should see today.
class PackageExpiryWarningNotice {
  const PackageExpiryWarningNotice({
    required this.plan,
    required this.enrollment,
    required this.kind,
    required this.endsAt,
    required this.sessionsLeft,
  });

  final MembershipPlan plan;
  final ClientPlanEnrollment enrollment;
  final PackageExpiryWarningKind kind;
  final String endsAt;
  final int sessionsLeft;

  String get title => packageExpiryWarningTitle(kind);
  String get body => packageExpiryWarningBody(
        kind: kind,
        planName: plan.name,
        endsAt: endsAt,
        sessionsLeft: sessionsLeft,
      );
  String get dismissKey =>
      "${enrollment.planId}|${enrollment.startDate}|${packageExpiryWarningKindKey(kind)}";
}

/// Warnings due today for this client's active packages.
List<PackageExpiryWarningNotice> duePackageExpiryWarnings(
  ClientInfo info,
  List<MembershipPlan> plans,
  int Function(MembershipPlan plan) sessionsLeft, {
  String? today,
}) {
  final day = today ?? isoTodayPacific();
  final byId = {for (final plan in plans) plan.id: plan};
  final out = <PackageExpiryWarningNotice>[];
  for (final entry in info.plans) {
    final plan = byId[entry.planId];
    if (plan == null || plan.kind != PlanKind.package) continue;
    final left = sessionsLeft(plan);
    final kind = packageExpiryWarningKind(
      today: day,
      endsAt: entry.endsAt,
      sessionsLeft: left,
      status: entry.status,
    );
    if (kind == null) continue;
    final ends = (entry.endsAt ?? "").trim();
    out.add(PackageExpiryWarningNotice(
      plan: plan,
      enrollment: entry,
      kind: kind,
      endsAt: ends.length >= 10 ? ends.substring(0, 10) : day,
      sessionsLeft: left,
    ));
  }
  return out;
}
