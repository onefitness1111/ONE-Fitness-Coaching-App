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

  /// Omitted for the slot plan so the deployed cancel request stays the same.
  final String? entryId;

  String? get requestPlanId => slotPlan ? null : planId;
}

HubPurchaseTarget hubPurchaseTarget(ClientInfo info, HeldMembership purchase) {
  final slotPlan = purchase.plan.id == info.membershipPlanId;
  return HubPurchaseTarget(
    planId: purchase.plan.id,
    planName: purchase.plan.name,
    entryKey: purchase.key,
    slotPlan: slotPlan,
    entryId: slotPlan ? null : membershipCancelWireKey(info.plans, purchase.key),
  );
}

/// Change Access and the slot Cancel button belong on the billing
/// membership. A package shown on top does not take those controls.
bool hubShowsSlotControls(ClientInfo info, MembershipPlan? shown) =>
    shown != null && shown.id == info.membershipPlanId;
