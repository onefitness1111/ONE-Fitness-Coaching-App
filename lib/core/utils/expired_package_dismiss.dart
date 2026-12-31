import "package:shared_preferences/shared_preferences.dart";

import "../../data/models/client_plan.dart";
import "../supabase/supabase_service.dart";
import "package_expiry.dart";

/// Prefs key for one signed-in person's dismissed expired-package cards.
String expiredPackageDismissPrefsKey(String userId) =>
    "expired_package_notice_dismissed:$userId";

/// Purchase id for a dismiss. Prefers [ClientPlanEnrollment.entryId].
/// Older rows without one fall back to plan and start date so the same
/// expiry stays addressable.
String expiredPackageEnrollmentId(ClientPlanEnrollment enrollment) {
  final id = enrollment.entryId?.trim() ?? "";
  if (id.isNotEmpty) return id;
  final start = enrollment.startDate.trim();
  final day = start.length >= 10 ? start.substring(0, 10) : start;
  return "${enrollment.planId}|$day";
}

/// One expired enrollment, including the day it ended. A later expiry of
/// a different purchase, or the same purchase ending on a new date, is a
/// different key and shows the dashboard card again.
String expiredPackageDismissId(ExpiredPackage expired) =>
    "${expiredPackageEnrollmentId(expired.enrollment)}|${expired.expiredOn}";

/// Signed-in auth id when a session is ready; otherwise the client id
/// already on the dashboard. Tests without Supabase use the client id.
String expiredPackageDismissUserId(String clientId) {
  if (SupabaseService.isReady) {
    try {
      final id = SupabaseService.currentUser?.id.trim() ?? "";
      if (id.isNotEmpty) return id;
    } catch (_) {}
  }
  return clientId.trim();
}

/// Local-only record of dashboard expired-package cards this person closed.
class ExpiredPackageDismissStore {
  ExpiredPackageDismissStore._();

  static Future<Set<String>> load(String userId) async {
    if (userId.isEmpty) return {};
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getStringList(expiredPackageDismissPrefsKey(userId))?.toSet() ?? {};
    } catch (_) {
      return {};
    }
  }

  static Future<bool> isDismissed(String userId, String dismissId) async {
    if (userId.isEmpty || dismissId.isEmpty) return false;
    final saved = await load(userId);
    return saved.contains(dismissId);
  }

  static Future<void> dismiss(String userId, String dismissId) async {
    if (userId.isEmpty || dismissId.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = expiredPackageDismissPrefsKey(userId);
      final next = {...(prefs.getStringList(key) ?? const <String>[]), dismissId};
      await prefs.setStringList(key, next.toList());
    } catch (_) {}
  }
}
