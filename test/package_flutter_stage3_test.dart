import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/utils/membership_entries.dart";
import "package:onefitness/core/utils/membership_utils.dart";
import "package:onefitness/core/utils/package_entry_load.dart";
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
}) =>
    ClientInfo(
      id: "c1",
      name: "Test",
      membershipPlanId: slot,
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
  test("R-P1-2a session-low notice load retries without entry_key", () {
    final source = File("lib/core/supabase/supabase_service.dart").readAsStringSync();
    expect(source.contains('select("kind, plan_id, enrollment_start, entry_key, title, body")'), isTrue);
    expect(source.contains('if (!error.toString().contains("entry_key")) rethrow;'), isTrue);
    expect(source.contains('select("kind, plan_id, enrollment_start, title, body")'), isTrue);
  });

  test("R-P1-2b roster and bootstrap loads attach package booking assignments", () {
    final service = File("lib/core/supabase/supabase_service.dart").readAsStringSync();
    final boot = File("lib/data/providers/supabase_bootstrap_provider.dart").readAsStringSync();
    expect(service.contains("return _attachPackageEntries(roster);"), isTrue);
    expect(service.contains("attachPackageEntries"), isTrue);
    expect("attachPackageEntries".allMatches(boot).length, greaterThanOrEqualTo(4));
    expect(service.contains(".range(from, from + packageEntryPageSize - 1)"), isTrue);
  });

  test("R-P1-3a and A7-a remaining-session save names the purchase and its used count", () {
    final profile = File("lib/features/trainer/clients/profile_tab.dart").readAsStringSync();
    expect(profile.contains("entryKey: entryKey"), isTrue);
    expect(profile.contains("remaining + selected.used"), isTrue);
    expect(profile.contains("used: board.primary?.plan.id == plan.id ? board.primary!.used"), isTrue);
    final info = _client(
      load: PackageEntryLoad.loaded,
      entries: {"b1": "pack-old"},
      plans: const [
        ClientPlanEnrollment(planId: "pack", status: "active", startDate: "2026-12-01", entryId: "pack-old", maxSessionsOverride: 8),
        ClientPlanEnrollment(planId: "pack", status: "active", startDate: "2026-12-20", entryId: "pack-new", primary: true, maxSessionsOverride: 8),
      ],
    );
    final board = membershipBoard(info, [_package], [_book("b1")]);
    expect(board.primary?.key, "pack-new");
    expect(board.primary?.used, 0);
    expect(board.others.single.key, "pack-old");
    expect(board.others.single.used, 1);
  });

  test("R-P1-6 local dismiss keeps the other purchase notice", () {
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
    expect(
      noticeSurvivesDismiss(
        planId: "pack",
        enrollmentStart: "2026-12-01",
        kind: "package_used_up",
        entryKey: "used-a",
        dismissedPlanId: "pack",
        dismissedStart: "2026-12-01",
        dismissedKind: "package_used_up",
        dismissedEntryKey: "used-a",
      ),
      isFalse,
    );
  });

  test("A8-a and A8-b assignment load states do not add sessions", () {
    expect(packageEntryLoadState(absent: true, failed: false, partial: false), PackageEntryLoad.absent);
    expect(packageEntryLoadState(absent: false, failed: false, partial: false), PackageEntryLoad.loaded);
    expect(packageEntryLoadState(absent: false, failed: false, partial: true), PackageEntryLoad.partial);
    expect(packageEntryLoadState(absent: false, failed: true, partial: false), PackageEntryLoad.failed);
    expect(packageEntryPageIsFull(1000), isTrue);
    expect(packageEntryPageIsFull(999), isFalse);

    final bookings = [_book("b1"), _book("b2")];
    final loaded = _client(load: PackageEntryLoad.loaded, entries: {"b1": "pack-1"});
    expect(membershipBoard(loaded, [_member, _package], bookings).all.firstWhere((row) => row.plan.id == "pack").used, 1);

    final partial = _client(load: PackageEntryLoad.partial, entries: {"b1": "pack-1"});
    expect(sessionsRemainingBalance(partial, _package, bookings), lessThan(sessionsRemainingBalance(loaded, _package, bookings) + 1));
    expect(sessionsLeftToBook(partial, _package, bookings), lessThanOrEqualTo(sessionsLeftToBook(_client(load: PackageEntryLoad.absent), _package, bookings)));

    final failed = _client(load: PackageEntryLoad.failed);
    expect(sessionsRemainingBalance(failed, _package, bookings), 0);
    expect(sessionsLeftToBook(failed, _package, bookings), 0);
    expect(membershipBoard(failed, [_member, _package], bookings).all.firstWhere((row) => row.plan.id == "pack").left, 0);
  });

  test("A8-c booking limit stays on the server assignment", () {
    final sql = File("supabase/migrations/20261230190000_package_entry_session_count.sql").readAsStringSync();
    expect(sql.contains("sessions_toward_booking_limit"), isTrue);
    expect(sql.contains("package_booking_entries"), isTrue);
    final booking = File("lib/core/utils/booking_utils.dart").readAsStringSync();
    expect(booking.contains("membershipBoard"), isTrue);
  });

  test("Dart purchase keys match package_entry_match_key and purchase_identities", () {
    const legacy = ClientPlanEnrollment(
      planId: "pkg-8",
      status: "active",
      startDate: "2026-12-01",
      paymentIntentId: "pi_123",
    );
    expect(membershipEntryKey(legacy, 0), "legacy:pkg-8:2026-12-01:0");
    expect(purchaseIdentityId("c1", legacy, 0), "sid:c1:pkg-8|2026-12-01|pi_123|0");
    const named = ClientPlanEnrollment(
      planId: "pkg-8",
      status: "active",
      startDate: "2026-12-01",
      entryId: "purchase-1",
    );
    expect(membershipEntryKey(named, 0), "purchase-1");
    expect(purchaseIdentityId("c1", named, 0), "purchase-1");
    final sql = File("supabase/migrations/20261230190000_package_entry_session_count.sql").readAsStringSync();
    expect(sql.contains("legacy:' || coalesce(p_entry->>'planId', '') || ':' || left(coalesce(p_entry->>'startDate', ''), 10)"), isTrue);
    expect(sql.contains("sid:' || p_client::text || ':' || public.purchase_fingerprint"), isTrue);
  });

  test("primary display follows plans[].primary when the slot differs", () {
    final info = _client();
    final board = membershipBoard(info, [_member, _package], const []);
    expect(info.membershipPlanId, "mem");
    expect(board.primary?.plan.id, "pack");
    expect(board.primary?.key, "pack-1");
    final badge = File("lib/features/client/dashboard/sessions_remaining_badge.dart").readAsStringSync();
    expect(badge.contains("board.primary?.plan"), isTrue);
  });

  test("Dart plan writes compare the snapshot and fall back before the lock exists", () {
    final source = File("lib/core/supabase/supabase_service.dart").readAsStringSync();
    expect(source.contains("replace_client_plans_locked"), isTrue);
    expect(source.contains("Plans changed. Read them again."), isTrue);
    expect(source.contains('Could not find the function'), isTrue);
    expect(source.contains("set_entry_sessions_remaining"), isTrue);
    expect(source.contains('params: {...base, "p_entry_key": entryKey}'), isTrue);
    expect(source.contains("await client.rpc(fn, params: base);"), isTrue);
  });
}
