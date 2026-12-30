import "../../data/models/client_info.dart";
import "../../data/models/client_plan.dart";
import "../../data/models/membership_plan.dart";

/// Freeze and cancellation live on the billing slot. They describe the
/// membership in that slot, not a package the client is looking at.
bool shownEntryIsSlotMembership(ClientInfo info, MembershipPlan? plan) =>
    plan != null && plan.kind == PlanKind.membership && plan.id == info.membershipPlanId;

bool shownEntryFrozen(ClientInfo info, MembershipPlan? plan) =>
    info.membershipPaused && shownEntryIsSlotMembership(info, plan);

bool shownEntryFreezeScheduled(ClientInfo info, MembershipPlan? plan) =>
    !info.membershipPaused &&
    (info.membershipPausedAt ?? "").isNotEmpty &&
    shownEntryIsSlotMembership(info, plan);

String? shownEntryCancelsAt(ClientInfo info, MembershipPlan? plan, {ClientPlanEnrollment? entry}) {
  final entryEnd = entry?.cancelsAt;
  if (entryEnd != null && entryEnd.isNotEmpty) return entryEnd;
  if (!shownEntryIsSlotMembership(info, plan)) return null;
  return info.membershipCancelsAt;
}
