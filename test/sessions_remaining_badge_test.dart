import "package:flutter/material.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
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

const _extra = MembershipPlan(
  id: "extra",
  name: "4 pack",
  kind: PlanKind.package,
  maxSessions: 4,
  allowedTypes: ["one-on-one"],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpBadge(
    WidgetTester tester, {
    required ClientInfo info,
    required List<Booking> bookings,
    required List<MembershipPlan> plans,
    required AppPalette palette,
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
            body: SessionsRemainingBadge(info: info, bookings: bookings),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Booking used(String id, {String planId = "pack"}) => Booking(
        id: id,
        clientId: "c1",
        trainerId: "t1",
        date: "2026-12-10",
        slot: 540,
        sessionType: planId == "pack" ? "semi-private" : "one-on-one",
        discipline: "strength",
        planId: planId,
        attendanceStatus: "checked-in",
      );

  for (final palette in [AppPalette.dark, AppPalette.light]) {
    testWidgets("low remaining and extra-package rows stay gold in ${palette.isDark ? "dark" : "light"} theme", (tester) async {
      final info = ClientInfo(
        id: "c1",
        name: "Alex",
        membershipPlanId: "pack",
        plans: const [
          ClientPlanEnrollment(planId: "pack", status: "active", startDate: "2026-12-01"),
          ClientPlanEnrollment(planId: "extra", status: "active", startDate: "2026-12-01"),
        ],
      );
      await pumpBadge(
        tester,
        info: info,
        bookings: [
          used("a"), used("b"), used("c"), used("d"), used("e"), used("f"), used("g"),
          used("x1", planId: "extra"),
          used("x2", planId: "extra"),
          used("x3", planId: "extra"),
          used("x4", planId: "extra"),
        ],
        plans: const [_package, _extra],
        palette: palette,
      );

      expect(find.textContaining("of 8 in package"), findsOneWidget);
      final remaining = tester.widget<Text>(find.text("1"));
      expect(remaining.style?.color, AppColors.gold);
      expect(remaining.style?.color, isNot(AppColors.danger));

      final extra = tester.widget<Text>(find.text("0 of 4 left"));
      expect(extra.style?.color, AppColors.gold);
      expect(extra.style?.color, isNot(AppColors.danger));
    });
  }

  testWidgets("a custom count names the plan's own number", (tester) async {
    final info = ClientInfo(
      id: "c1",
      name: "Coby",
      membershipPlanId: "pack",
      plans: const [
        ClientPlanEnrollment(
          planId: "pack",
          status: "active",
          startDate: "2026-12-01",
          maxSessionsOverride: 6,
        ),
      ],
    );
    await pumpBadge(
      tester,
      info: info,
      bookings: [used("a"), used("b"), used("c"), used("d"), used("e")],
      plans: const [_package],
      palette: AppPalette.dark,
    );
    expect(find.text("1"), findsOneWidget);
    expect(find.text("of 6 in package (adjusted from 8)"), findsOneWidget);
  });
}
