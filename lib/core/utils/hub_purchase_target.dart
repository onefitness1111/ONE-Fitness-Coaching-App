import "../../data/models/client_info.dart";
import "../../data/models/membership_plan.dart";
import "membership_entries.dart";

/// The purchase a hub control acts on. Captured when the flow starts so
/// preview, the dialog, and confirm all name the same purchase.
class HubPurchaseTarget {
  const HubPurchaseTarget({
    required this.planId,
    required this.planName,
    required this.entryKey,
    required this.slotPlan,
    this.entryId,
  });

  final String planId;
  final String planName;
  final String entryKey;
  final bool slotPlan;

  /// Omitted when the slot plan has one active purchase, so the deployed
  /// cancel request stays the same. Sent when two active purchases share
  /// the slot plan id, so the cancel function can resolve that purchase.
  final String? entryId;

  String? get requestPlanId => slotPlan ? null : planId;
}

/// True when more than one active purchase uses [planId].
bool slotPlanHasSeveralPurchases(ClientInfo info, String planId) =>
    info.plans.where((entry) => entry.planId == planId && entry.status == "active").length > 1;

/// Cancel key for a held purchase. The slot plan omits the key only while
/// that plan has a single active purchase.
String? hubCancelEntryId(ClientInfo info, String planId, String? entryKey) {
  final slotPlan = planId == info.membershipPlanId;
  if (slotPlan && !slotPlanHasSeveralPurchases(info, planId)) return null;
  return membershipCancelWireKey(info.plans, entryKey);
}

HubPurchaseTarget hubPurchaseTarget(ClientInfo info, HeldMembership purchase) {
  final slotPlan = purchase.plan.id == info.membershipPlanId;
  return HubPurchaseTarget(
    planId: purchase.plan.id,
    planName: purchase.plan.name,
    entryKey: purchase.key,
    slotPlan: slotPlan,
    entryId: hubCancelEntryId(info, purchase.plan.id, purchase.key),
  );
}

/// Change Access and the slot Cancel button belong on the billing
/// membership. A package shown on top does not take those controls.
bool hubShowsSlotControls(ClientInfo info, MembershipPlan? shown) =>
    shown != null && shown.id == info.membershipPlanId;
