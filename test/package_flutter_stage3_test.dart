import "package:flutter/material.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/utils/hub_purchase_target.dart";
import "package:onefitness/core/utils/membership_entries.dart";
import "package:onefitness/core/supabase/supabase_service.dart";
import "package:onefitness/core/utils/membership_utils.dart";
import "package:onefitness/core/utils/package_entry_load.dart";
import "package:onefitness/core/utils/plan_snapshot.dart";
import "package:onefitness/core/utils/session_low.dart";
import "package:onefitness/core/utils/shown_entry_state.dart";
import "package:onefitness/data/models/booking.dart";
import "package:onefitness/data/models/client_info.dart";
import "package:onefitness/data/models/client_plan.dart";
import "package:onefitness/data/models/membership_plan.dart";
import "package:onefitness/data/providers/client_providers.dart";
import "package:onefitness/features/client/dashboard/sessions_remaining_badge.dart";

const _package = MembershipPlan(
  id: "pack",
  name: "8 pack",
  kind: PlanKind.package,
  maxSessions: 8,
  allowedTypes: ["semi-private"],
);

const _member = MembershipPlan(
  id: "mem",
  name: "Membership",
  kind: PlanKind.membership,
  maxSessions: 4,
  allowedTypes: ["semi-private"],
);

ClientInfo _client({
  String? slot = "mem",
  List<ClientPlanEnrollment>? plans,
  Map<String, String> entries = const {},
  PackageEntryLoad load = PackageEntryLoad.absent,
  bool paused = false,
  String? cancelsAt,
}) =>
    ClientInfo(
      id: "c1",
      name: "Test",
      membershipPlanId: slot,
      membershipPaused: paused,
      membershipCancelsAt: cancelsAt,
      plans: plans ??
          const [
            ClientPlanEnrollment(planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mem-1"),
            ClientPlanEnrollment(planId: "pack", status: "active", startDate: "2026-12-02", entryId: "pack-1", primary: true),
          ],
      packageEntryByBooking: entries,
      packageEntryLoad: load,
    );

Booking _book(String id, {String attendance = "checked-in", String planId = "pack"}) => Booking(
      id: id,
      clientId: "c1",
      trainerId: "t1",
      date: "2026-12-10",
      slot: 540,
      sessionType: "semi-private",
      discipline: "strength",
      planId: planId,
      attendanceStatus: attendance,
    );

void main() {
  test("a failed or partial assignment load is not a ready count", () {
    expect(packageCountsReady(_client(load: PackageEntryLoad.failed)), isFalse);
    expect(packageCountsReady(_client(load: PackageEntryLoad.partial)), isFalse);
    expect(packageCountsReady(_client(load: PackageEntryLoad.loaded)), isTrue);
    expect(packageCountsReady(_client(load: PackageEntryLoad.absent)), isTrue);
  });

  test("a later failed read keeps the last complete assignment map", () {
    final previous = _client(load: PackageEntryLoad.loaded, entries: {"b1": "pack-1"});
    final failed = _client(load: PackageEntryLoad.failed);
    final kept = keepLastGoodPackageEntries(previous, failed);
    expect(kept.packageEntryLoad, PackageEntryLoad.loaded);
    expect(kept.packageEntryByBooking["b1"], "pack-1");
    final first = keepLastGoodPackageEntries(_client(), failed);
    expect(first.packageEntryLoad, PackageEntryLoad.failed);
  });

  test("failed package counts are marked unknown instead of zero", () {
    final failed = _client(load: PackageEntryLoad.failed);
    final board = membershipBoard(failed, [_member, _package], [_book("b1")]);
    final pack = board.all.firstWhere((row) => row.plan.id == "pack");
    expect(pack.countsKnown, isFalse);
    expect(clientHasZeroSessionsLeft(failed, _package, [_book("b1")]), isFalse);
  });

  test("a price or allowance change is a different plans snapshot", () {
    const before = ClientPlanEnrollment(planId: "pack", status: "active", startDate: "2026-12-01", entryId: "a", priceCents: 1000, maxSessionsOverride: 8);
    const afterPrice = ClientPlanEnrollment(planId: "pack", status: "active", startDate: "2026-12-01", entryId: "a", priceCents: 2000, maxSessionsOverride: 8);
    const afterCount = ClientPlanEnrollment(planId: "pack", status: "active", startDate: "2026-12-01", entryId: "a", priceCents: 1000, maxSessionsOverride: 3);
    expect(samePlanSnapshot([before], [before]), isTrue);
    expect(samePlanSnapshot([afterPrice], [before]), isFalse);
    expect(samePlanSnapshot([afterCount], [before]), isFalse);
    expect(originalPlansSnapshot(expected: [before], expectedJson: [before.toJson()]).single, before.toJson());
  });

  test("freeze and cancellation belong to the slot membership", () {
    final info = _client(paused: true, cancelsAt: "2027-01-15");
    expect(shownEntryFrozen(info, _package), isFalse);
    expect(shownEntryCancelsAt(info, _package), isNull);
    expect(shownEntryFrozen(info, _member), isTrue);
    expect(shownEntryCancelsAt(info, _member), "2027-01-15");
  });

  test("dismissing one notice keeps the other purchase", () {
    expect(
      noticeSurvivesDismiss(
        planId: "pack",
        enrollmentStart: "2026-12-01",
        kind: "package_used_up",
        entryKey: "keep-b",
        dismissedPlanId: "pack",
        dismissedStart: "2026-12-01",
        dismissedKind: "package_used_up",
        dismissedEntryKey: "used-a",
      ),
      isTrue,
    );
  });

  test("a package shown on top is cancelled as that package, and the slot request stays unchanged", () {
    final info = _client();
    final board = membershipBoard(info, [_member, _package], const []);
    final packageTarget = hubPurchaseTarget(info, board.primary!);
    expect(packageTarget.slotPlan, isFalse);
    expect(packageTarget.requestPlanId, "pack");
    expect(packageTarget.entryId, "pack-1");
    expect(packageTarget.planName, "8 pack");
    final slot = board.others.firstWhere((row) => row.plan.id == "mem");
    final slotTarget = hubPurchaseTarget(info, slot);
    expect(slotTarget.slotPlan, isTrue);
    expect(slotTarget.requestPlanId, isNull);
    expect(slotTarget.entryId, isNull);
    expect(hubShowsSlotControls(info, _package), isFalse);
    expect(hubShowsSlotControls(info.copyWith(membershipPlanId: "pack"), _package), isTrue);
  });

  test("two active purchases of the slot plan send the entry id", () {
    final info = _client(plans: const [
      ClientPlanEnrollment(planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mem-1"),
      ClientPlanEnrollment(planId: "mem", status: "active", startDate: "2026-12-15", entryId: "mem-2"),
      ClientPlanEnrollment(planId: "pack", status: "active", startDate: "2026-12-02", entryId: "pack-1", primary: true),
    ]);
    expect(hubCancelEntryId(info, "mem", "mem-2"), "mem-2");
    expect(hubCancelEntryId(info, "pack", "pack-1"), "pack-1");
  });

  test("saving plans keeps endedAt and expiredAt", () {
    final loaded = SupabaseService.enrollmentFromJson({
      "planId": "pack",
      "status": "ended",
      "startDate": "2026-12-01",
      "endedAt": "2026-12-20",
      "expiredAt": "2026-12-21",
    });
    final saved = loaded.copyWith(endsAt: "2026-12-22").toJson();
    expect(saved["endedAt"], "2026-12-20");
    expect(saved["expiredAt"], "2026-12-21");
    expect(saved["endsAt"], "2026-12-22");
    expect(samePlansJson([loaded.toJson()], [loaded.sourceJson]), isTrue);
    expect(plansConflictMessage, "This client's plans were just updated. Check the latest details and try again.");
  });

  test("purchase keys stay stable", () {
    const legacy = ClientPlanEnrollment(planId: "pkg-8", status: "active", startDate: "2026-12-01", paymentIntentId: "pi_123");
    expect(membershipEntryKey(legacy, 0), "legacy:pkg-8:2026-12-01:0");
    expect(purchaseIdentityId("c1", legacy, 0), "sid:c1:pkg-8|2026-12-01|pi_123|0");
  });

  testWidgets("the badge shows the load error instead of zero sessions", (tester) async {
    AppColors.apply(AppPalette.dark);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(membershipPlansProvider.notifier).setAll(const [_member, _package]);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: SessionsRemainingBadge(
              info: _client(load: PackageEntryLoad.failed),
              bookings: [_book("b1")],
            ),
          ),
        ),
      ),
    );
    expect(find.text("Couldn't load your sessions"), findsOneWidget);
    expect(find.text("Retry"), findsOneWidget);
    expect(find.text("0"), findsNothing);
  });

  testWidgets("a frozen membership does not label the shown package frozen", (tester) async {
    AppColors.apply(AppPalette.dark);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(membershipPlansProvider.notifier).setAll(const [_member, _package]);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: SessionsRemainingBadge(
              info: _client(paused: true, cancelsAt: "2027-01-15", load: PackageEntryLoad.loaded),
              bookings: const [],
            ),
          ),
        ),
      ),
    );
    expect(find.textContaining("Frozen"), findsNothing);
    expect(find.textContaining("Membership cancelled"), findsNothing);
    expect(find.text("8 pack"), findsOneWidget);
  });
}
