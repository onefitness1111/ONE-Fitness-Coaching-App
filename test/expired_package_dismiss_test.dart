import "dart:io";

import "package:flutter/material.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/utils/expired_package_dismiss.dart";
import "package:onefitness/core/utils/package_expiry.dart";
import "package:onefitness/core/widgets/expired_package_notice.dart";
import "package:onefitness/data/models/client_info.dart";
import "package:onefitness/data/models/client_plan.dart";
import "package:onefitness/data/models/membership_plan.dart";
import "package:onefitness/data/providers/client_providers.dart";
import "package:onefitness/features/client/dashboard/dashboard_expired_package_notice.dart";
import "package:onefitness/features/client/dashboard/sessions_remaining_badge.dart";
import "package:shared_preferences/shared_preferences.dart";

const _package = MembershipPlan(
  id: "pkg-8",
  name: "8 Semi-Private Package",
  kind: PlanKind.package,
  maxSessions: 8,
  priceCents: 36000,
  allowedTypes: ["semi-private"],
);

const _laterPackage = MembershipPlan(
  id: "pkg-4",
  name: "4 Semi-Private Package",
  kind: PlanKind.package,
  maxSessions: 4,
  priceCents: 20000,
  allowedTypes: ["semi-private"],
);

ExpiredPackage _expired({
  required String entryId,
  required String expiredOn,
  String planId = "pkg-8",
  int sessionsRemaining = 7,
  String startDate = "2026-11-19",
}) {
  return ExpiredPackage(
    plan: planId == "pkg-8" ? _package : _laterPackage,
    enrollment: ClientPlanEnrollment(
      planId: planId,
      status: "expired",
      startDate: startDate,
      endsAt: expiredOn,
      entryId: entryId,
      sessionsRemainingAtExpiry: sessionsRemaining,
    ),
    expiredOn: expiredOn,
    sessionsRemaining: sessionsRemaining,
  );
}

ClientInfo _expiredInfo({
  String id = "client-1",
  String entryId = "enroll-8",
  String endsAt = "2026-12-19",
  String planId = "pkg-8",
}) =>
    ClientInfo(
      id: id,
      name: "Alex",
      membershipPlanId: planId,
      plans: [
        ClientPlanEnrollment(
          planId: planId,
          status: "expired",
          startDate: "2026-11-19",
          endsAt: endsAt,
          entryId: entryId,
          sessionsRemainingAtExpiry: 7,
        ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test("dismiss key is enrollment id plus expiredOn", () {
    final expired = _expired(entryId: "enroll-8", expiredOn: "2026-12-19");
    expect(expiredPackageEnrollmentId(expired.enrollment), "enroll-8");
    expect(expiredPackageDismissId(expired), "enroll-8|2026-12-19");
  });

  test("legacy rows without an entry id still get a stable dismiss key", () {
    const enrollment = ClientPlanEnrollment(
      planId: "pkg-8",
      status: "expired",
      startDate: "2026-11-19",
      endsAt: "2026-12-19",
    );
    expect(expiredPackageEnrollmentId(enrollment), "pkg-8|2026-11-19");
  });

  test("prefs are scoped per signed-in user", () {
    expect(
      expiredPackageDismissPrefsKey("client-a"),
      "expired_package_notice_dismissed:client-a",
    );
    expect(
      expiredPackageDismissPrefsKey("client-b"),
      isNot(expiredPackageDismissPrefsKey("client-a")),
    );
  });

  test("dismissal persists locally and a newer expiry is a different key", () async {
    const userId = "client-1";
    final first = expiredPackageDismissId(_expired(entryId: "enroll-8", expiredOn: "2026-12-19"));
    final newer = expiredPackageDismissId(_expired(
      entryId: "enroll-4",
      expiredOn: "2026-12-28",
      planId: "pkg-4",
      startDate: "2026-12-20",
    ));

    expect(await ExpiredPackageDismissStore.isDismissed(userId, first), isFalse);
    await ExpiredPackageDismissStore.dismiss(userId, first);
    expect(await ExpiredPackageDismissStore.isDismissed(userId, first), isTrue);
    expect(await ExpiredPackageDismissStore.isDismissed(userId, newer), isFalse);
    expect(await ExpiredPackageDismissStore.isDismissed("client-2", first), isFalse);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(expiredPackageDismissPrefsKey(userId)), [first]);
  });

  Future<void> pumpBadge(
    WidgetTester tester, {
    required ClientInfo info,
    List<MembershipPlan> plans = const [_package, _laterPackage],
    AppPalette palette = AppPalette.dark,
  }) async {
    AppColors.apply(palette);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(membershipPlansProvider.notifier).setAll(plans);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: SessionsRemainingBadge(
              info: info,
              bookings: const [],
              onBuyPackage: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets("dashboard expired card shows a Dismiss control", (tester) async {
    await pumpBadge(tester, info: _expiredInfo());
    expect(find.text("Your 8 Semi-Private Package expired on December 19, 2026."), findsOneWidget);
    expect(find.byTooltip("Dismiss"), findsOneWidget);
    expect(find.byKey(const Key("expired-package-dismiss")), findsOneWidget);

    final box = tester.getSize(find.byKey(const Key("expired-package-dismiss")));
    expect(box.width, ExpiredPackageNotice.dismissHitSize);
    expect(box.height, ExpiredPackageNotice.dismissHitSize);
  });

  testWidgets("dismiss hides the dashboard card and stays hidden after restart", (tester) async {
    final info = _expiredInfo();
    await pumpBadge(tester, info: info);
    await tester.tap(find.byTooltip("Dismiss"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.textContaining("expired on"), findsNothing);
    expect(find.byTooltip("Dismiss"), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await pumpBadge(tester, info: info);
    expect(find.textContaining("expired on"), findsNothing);
    expect(find.byTooltip("Dismiss"), findsNothing);
  });

  testWidgets("a newer expired package shows the dashboard card again", (tester) async {
    await pumpBadge(tester, info: _expiredInfo());
    await tester.tap(find.byTooltip("Dismiss"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.textContaining("expired on"), findsNothing);

    await pumpBadge(
      tester,
      info: ClientInfo(
        id: "client-1",
        name: "Alex",
        membershipPlanId: "pkg-4",
        plans: const [
          ClientPlanEnrollment(
            planId: "pkg-8",
            status: "expired",
            startDate: "2026-11-19",
            endsAt: "2026-12-19",
            entryId: "enroll-8",
            sessionsRemainingAtExpiry: 7,
          ),
          ClientPlanEnrollment(
            planId: "pkg-4",
            status: "expired",
            startDate: "2026-12-20",
            endsAt: "2026-12-28",
            entryId: "enroll-4",
            sessionsRemainingAtExpiry: 2,
          ),
        ],
      ),
    );
    expect(find.text("Your 4 Semi-Private Package expired on December 28, 2026."), findsOneWidget);
    expect(find.byTooltip("Dismiss"), findsOneWidget);
  });

  testWidgets("buying a new package hides the expired card", (tester) async {
    await pumpBadge(
      tester,
      info: ClientInfo(
        id: "client-1",
        name: "Alex",
        membershipPlanId: "pkg-8",
        plans: const [
          ClientPlanEnrollment(
            planId: "pkg-8",
            status: "expired",
            startDate: "2026-11-19",
            endsAt: "2026-12-19",
            entryId: "enroll-8",
            sessionsRemainingAtExpiry: 7,
          ),
          ClientPlanEnrollment(
            planId: "pkg-8",
            status: "active",
            startDate: "2026-12-30",
            endsAt: "2027-01-30",
            entryId: "enroll-8b",
          ),
        ],
      ),
    );
    expect(find.textContaining("expired on"), findsNothing);
    expect(find.byTooltip("Dismiss"), findsNothing);
    expect(find.text("8 Semi-Private Package"), findsOneWidget);
  });

  testWidgets("booking and hub notices stay without a Dismiss control", (tester) async {
    AppColors.apply(AppPalette.dark);
    final expired = _expired(entryId: "enroll-8", expiredOn: "2026-12-19");
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ExpiredPackageNotice(expired: expired, onBuy: () {}),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining("expired on December 19, 2026"), findsOneWidget);
    expect(find.byTooltip("Dismiss"), findsNothing);
    expect(find.byKey(const Key("expired-package-dismiss")), findsNothing);
  });

  testWidgets("dashboard dismiss works in light and dark themes", (tester) async {
    for (final palette in [AppPalette.dark, AppPalette.light]) {
      SharedPreferences.setMockInitialValues({});
      await pumpBadge(tester, info: _expiredInfo(), palette: palette);
      expect(find.byTooltip("Dismiss"), findsOneWidget);
      final icon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const Key("expired-package-dismiss")),
          matching: find.byType(Icon),
        ),
      );
      expect(icon.color, AppColors.mute);
    }
  });

  test("booking, membership hub, and coach profile sources stay unchanged", () {
    final booking = File("lib/features/client/booking/booking_screen.dart").readAsStringSync();
    final hub = File("lib/features/client/drawer_screens/membership_hub_screen.dart").readAsStringSync();
    final coach = File("lib/features/trainer/clients/profile_tab.dart").readAsStringSync();
    expect(booking, contains("return ExpiredPackageNotice(expired: expired!, onBuy: onGoMemberships);"));
    expect(booking, isNot(contains("onDismiss")));
    expect(hub, contains("ExpiredPackageNotice("));
    expect(hub, isNot(contains("onDismiss")));
    expect(coach, contains("expiredPackageHeadline"));
    expect(coach, isNot(contains("DashboardExpiredPackageNotice")));
    expect(coach, isNot(contains("ExpiredPackageDismissStore")));
  });

  testWidgets("dashboard notice uses the stored user key", (tester) async {
    AppColors.apply(AppPalette.dark);
    final expired = _expired(entryId: "enroll-8", expiredOn: "2026-12-19");
    await ExpiredPackageDismissStore.dismiss("client-1", expiredPackageDismissId(expired));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DashboardExpiredPackageNotice(
            expired: expired,
            userId: "client-1",
            onBuy: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.textContaining("expired on"), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DashboardExpiredPackageNotice(
            expired: expired,
            userId: "client-2",
            onBuy: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.textContaining("expired on December 19, 2026"), findsOneWidget);
  });
}
