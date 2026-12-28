import "../../data/models/client_info.dart";
import "../../data/models/client_plan.dart";
import "../../data/models/membership_plan.dart";
import "date_utils.dart";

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
