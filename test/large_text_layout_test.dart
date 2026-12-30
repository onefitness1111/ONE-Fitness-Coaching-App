import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:lucide_flutter/lucide_flutter.dart";
import "package:shared_preferences/shared_preferences.dart";

import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/core/theme/text_scale.dart";
import "package:onefitness/core/utils/date_utils.dart";
import "package:onefitness/core/widgets/animated_tab_icon.dart";
import "package:onefitness/core/widgets/app_buttons.dart";
import "package:onefitness/core/widgets/app_card.dart";
import "package:onefitness/core/widgets/centered_title_bar.dart";
import "package:onefitness/core/widgets/segmented_toggle.dart";
import "package:onefitness/data/models/availability_block.dart";
import "package:onefitness/data/models/client_plan.dart";
import "package:onefitness/data/models/membership_plan.dart";
import "package:onefitness/data/models/tour_step.dart";
import "package:onefitness/data/models/trainer.dart";
import "package:onefitness/data/providers/client_providers.dart";
import "package:onefitness/data/providers/platform_settings_provider.dart";
import "package:onefitness/data/providers/supabase_bootstrap_provider.dart";
import "package:onefitness/data/providers/trainer_providers.dart";
import "package:onefitness/features/client/booking/date_strip.dart";
import "package:onefitness/features/client/dashboard/sessions_remaining_badge.dart";
import "package:onefitness/features/client/shell/client_shell.dart";
import "package:onefitness/features/client/shell/client_shell_state.dart";
import "package:onefitness/features/trainer/shell/trainer_shell.dart";
import "package:onefitness/features/trainer/shell/trainer_shell_state.dart";
import "package:onefitness/main.dart";

const _phone = Size(390, 844);
const _longPackage = MembershipPlan(
  id: "oneonone-36",
  name: "36 One-on-One Sessions",
  kind: PlanKind.package,
  maxSessions: 36,
  allowedTypes: ["one-on-one"],
  priceCents: 84000,
);
const _gymAccess = MembershipPlan(
  id: "enrich-gym",
  name: "Enrich Gym Access",
  kind: PlanKind.membership,
  maxSessions: 0,
  allowedTypes: ["gym-access"],
  priceCents: 4900,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> setPhone(WidgetTester tester, {double textScale = 2.0}) async {
    tester.view.physicalSize = _phone;
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Widget framedApp({required Widget home, required bool dark}) {
    AppColors.apply(dark ? AppPalette.dark : AppPalette.light);
    return MaterialApp(
      theme: AppTheme.themeFor(dark ? ThemeMode.dark : ThemeMode.light, Brightness.light),
      home: home,
    );
  }

  List<Object> takeErrors(WidgetTester tester) {
    final errors = <Object>[];
    Object? next = tester.takeException();
    while (next != null) {
      errors.add(next);
      next = tester.takeException();
    }
    return errors;
  }

  void expectNoOverflow(WidgetTester tester) {
    final errors = takeErrors(tester);
    expect(
      errors.where((e) => e.toString().contains("overflowed")),
      isEmpty,
      reason: errors.join("\n"),
    );
    expect(errors, isEmpty, reason: errors.join("\n"));
  }

  testWidgets("app root keeps the device text size instead of clamping it", (tester) async {
    SharedPreferences.setMockInitialValues({});
    await setPhone(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          supabaseBootstrapProvider.overrideWith((ref) async {}),
        ],
        child: const OneFitnessApp(),
      ),
    );
    await tester.pumpAndSettle();

    final scaler = MediaQuery.textScalerOf(tester.element(find.text("Sign in")));
    final factor = scaler.scale(14) / 14;
    expect(factor, closeTo(2.0, 0.001));
    expectNoOverflow(tester);
  });

  testWidgets("booking day pills keep weekday labels on one line at 2.0x", (tester) async {
    await setPhone(tester);
    await tester.pumpWidget(
      framedApp(
        dark: false,
        home: Scaffold(
          body: DateStrip(
            date: isoToday(),
            onSelect: (_) {},
            disablePast: true,
            dayFill: (_) => null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (final label in ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]) {
      final finder = find.text(label);
      if (finder.evaluate().isEmpty) continue;
      final paragraph = tester.renderObject<RenderParagraph>(finder);
      expect(paragraph.didExceedMaxLines, isFalse, reason: "$label wrapped");
      expect(paragraph.size.height, lessThan(28), reason: "$label broke onto a second line");
    }
    expect(find.text("Open"), findsOneWidget);
    expect(find.text("Booked"), findsOneWidget);
    expect(find.text("Full"), findsOneWidget);
    expectNoOverflow(tester);
  });

  for (final scale in [1.3, 1.6, 2.0]) {
    for (final dark in [false, true]) {
      testWidgets("client tabs survive textScaler $scale ${dark ? "dark" : "light"}", (tester) async {
        SharedPreferences.setMockInitialValues({});
        await setPhone(tester, textScale: scale);
        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(waiversProvider.notifier).setAll(const []);
        container.read(earnedBadgesProvider.notifier).setAll(const []);
        container.read(clientRecordProvider.notifier).update(
              (r) => r.copyWith(tourSeenDashboard: true, tourSeenDrawer: true),
            );
        container.read(clientInfoProvider.notifier).update(
              (c) => c.copyWith(
                plans: [
                  ...c.plans,
                  const ClientPlanEnrollment(planId: "oneonone-package", status: "active", startDate: "2026-06-01"),
                ],
              ),
            );
        container.read(trainersProvider.notifier).setAll([
          Trainer(
            id: "chris",
            name: "Chris",
            coachName: "Coach Chris",
            locationName: "Enrich Fitness",
            availability: const [
              AvailabilityBlock(
                sessionType: "semi-private",
                discipline: "personal-training",
                byDay: {
                  0: [420, 480, 600, 660],
                  1: [420, 480, 600, 660],
                  2: [420, 480, 600, 660],
                  3: [420, 480, 600, 660],
                  4: [420, 480, 600, 660],
                  5: [420, 480, 600, 660],
                  6: [420, 480, 600, 660],
                },
              ),
            ],
          ),
        ]);
        container.read(platformSettingsProvider.notifier).update(
              (s) => s.copyWith(
                offeredSessionTypes: const ["semi-private", "one-on-one"],
                offeredDisciplines: const ["personal-training", "boxing"],
              ),
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: framedApp(dark: dark, home: const ClientShell()),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        for (final screen in ["dashboard", "plans", "booking", "chat", "memberships", "settings"]) {
          container.read(clientScreenProvider.notifier).go(screen);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          expectNoOverflow(tester);
        }

        if (scale == 2.0) {
          container.read(clientScreenProvider.notifier).go("dashboard");
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          final dashboardTitle = find.descendant(
            of: find.byType(CenteredTitleBar),
            matching: find.text("Dashboard"),
          );
          expect(dashboardTitle, findsOneWidget);
          expect(
            tester.renderObject<RenderParagraph>(dashboardTitle).didExceedMaxLines,
            isFalse,
            reason: "Dashboard title wrapped mid-word",
          );

          container.read(clientScreenProvider.notifier).go("booking");
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          for (final label in ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"]) {
            final finder = find.descendant(of: find.byType(DateStrip), matching: find.text(label));
            if (finder.evaluate().isEmpty) continue;
            final box = tester.getSize(finder);
            expect(box.height, lessThan(28), reason: "$label wrapped on the booking strip");
          }
        }
      });
    }
  }

  testWidgets("client drawer header keeps a long name on a full-width row", (tester) async {
    await setPhone(tester);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(waiversProvider.notifier).setAll(const []);
    container.read(earnedBadgesProvider.notifier).setAll(const []);
    container.read(clientInfoProvider.notifier).update(
          (info) => info.copyWith(name: "David Kaplan", city: "Los Angeles"),
        );
    container.read(clientRecordProvider.notifier).update(
          (r) => r.copyWith(tourSeenDashboard: true, tourSeenDrawer: true),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: framedApp(dark: true, home: const ClientShell()),
      ),
    );
    await tester.pumpAndSettle();

    tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
    await tester.pumpAndSettle();

    expect(find.text("David Kaplan"), findsOneWidget);
    expect(find.text("Los Angeles"), findsOneWidget);

    final nameBox = tester.getSize(find.text("David Kaplan"));
    expect(nameBox.width, greaterThan(150));
    expectNoOverflow(tester);
  });

  testWidgets("client bottom nav labels stay intact at large text", (tester) async {
    await setPhone(tester);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(waiversProvider.notifier).setAll(const []);
    container.read(earnedBadgesProvider.notifier).setAll(const []);
    container.read(clientRecordProvider.notifier).update(
          (r) => r.copyWith(tourSeenDashboard: true, tourSeenDrawer: true),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: framedApp(dark: true, home: const ClientShell()),
      ),
    );
    await tester.pumpAndSettle();

    for (final label in ["Dashboard", "Plans", "Booking", "Chat", "Access Hub"]) {
      final finder = find.descendant(
        of: find.byType(AnimatedTabIcon),
        matching: find.text(label),
      );
      expect(finder, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(finder);
      expect(paragraph.didExceedMaxLines, isFalse, reason: "$label should not truncate");
    }
    expectNoOverflow(tester);
  });

  testWidgets("coach and owner bottom nav labels stay intact at large text", (tester) async {
    await setPhone(tester);

    Future<void> pumpStaff(String who) async {
      SharedPreferences.setMockInitialValues({});
      await StaffTour.markSeen(who, who == "owner" ? "owner-home" : "coach-home");
      await StaffTour.markSeen(who, who == "owner" ? "owner-menu" : "coach-menu");
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(trainerAuthProvider.notifier).signIn(who);
      container.read(trainerModeProvider.notifier).reset();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: framedApp(dark: false, home: const TrainerShell()),
        ),
      );
      await tester.pumpAndSettle();
    }

    final coachContainer = ProviderContainer();
    final coachId = coachContainer.read(trainersProvider).first.id;
    coachContainer.dispose();

    await pumpStaff(coachId);
    for (final label in ["Dashboard", "Clients", "Chat", "Schedule"]) {
      final finder = find.descendant(
        of: find.byType(AnimatedTabIcon),
        matching: find.text(label),
      );
      expect(finder, findsOneWidget);
      expect(tester.renderObject<RenderParagraph>(finder).didExceedMaxLines, isFalse);
    }
    expectNoOverflow(tester);

    await pumpStaff("owner");
    for (final mode in ["dashboard", "clients", "chat", "schedule", "staff"]) {
      final container = ProviderScope.containerOf(tester.element(find.byType(TrainerShell)));
      container.read(trainerModeProvider.notifier).go(mode);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expectNoOverflow(tester);
      if (mode == "schedule") {
        final scheduleTitle = find.descendant(
          of: find.byType(CenteredTitleBar),
          matching: find.text("Schedule"),
        );
        expect(scheduleTitle, findsOneWidget);
        expect(
          tester.renderObject<RenderParagraph>(scheduleTitle).didExceedMaxLines,
          isFalse,
          reason: "Schedule title wrapped mid-word",
        );
      }
    }
    for (final label in ["Dashboard", "Clients", "Chat", "Schedule", "Staff"]) {
      final finder = find.descendant(
        of: find.byType(AnimatedTabIcon),
        matching: find.text(label),
      );
      expect(finder, findsOneWidget);
      expect(tester.renderObject<RenderParagraph>(finder).didExceedMaxLines, isFalse);
    }

    await tester.tap(find.byIcon(LucideIcons.menu));
    await tester.pumpAndSettle();
    expect(find.text("ONE Fitness"), findsOneWidget);
    expectNoOverflow(tester);
  });

  testWidgets("dashboard package card and secondary membership row wrap cleanly", (tester) async {
    await setPhone(tester);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(membershipPlansProvider.notifier).setAll(const [_longPackage, _gymAccess]);
    container.read(clientInfoProvider.notifier).update(
          (info) => info.copyWith(
            name: "Alexander Montgomery",
            city: "Los Angeles",
            membershipPlanId: _longPackage.id,
            plans: const [
              ClientPlanEnrollment(planId: "oneonone-36", status: "active", startDate: "2026-06-01"),
              ClientPlanEnrollment(planId: "enrich-gym", status: "active", startDate: "2026-06-01"),
            ],
          ),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: framedApp(
          dark: true,
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: SessionsRemainingBadge(
                info: container.read(clientInfoProvider),
                bookings: const [],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text("36 One-on-One Sessions"), findsOneWidget);
    expect(find.text("PACKAGE"), findsOneWidget);
    expectNoOverflow(tester);
  });

  testWidgets("shared buttons, toggle, card, and title bar survive 2.0x on a narrow phone", (tester) async {
    await setPhone(tester, textScale: 2.0);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: PreferredSize(
            preferredSize: const Size.fromHeight(88),
            child: CenteredTitleBar(
              title: "Build Nutrition Program",
              leading: [
                IconButton(onPressed: () {}, icon: const Icon(Icons.menu)),
              ],
            ),
          ),
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                const AppCard(child: Text("Session remaining this month")),
                SegmentedToggle(
                  labels: const ["Workout", "Nutrition", "Habits"],
                  index: 0,
                  onChanged: (_) {},
                ),
                const SizedBox(height: 12),
                BtnGold(full: true, onPressed: () {}, child: const Text("Recurring Booking")),
                const SizedBox(height: 8),
                BtnGhost(full: true, onPressed: () {}, child: const Text("View membership details")),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text("Workout"), findsOneWidget);
    expect(find.text("Recurring Booking"), findsOneWidget);
    final title = find.descendant(
      of: find.byType(CenteredTitleBar),
      matching: find.text("Build Nutrition Program"),
    );
    expect(title, findsOneWidget);
    expect(tester.renderObject<RenderParagraph>(title).didExceedMaxLines, isFalse);
    expectNoOverflow(tester);
  });

  test("chrome text scale stays at 1.3", () {
    expect(kChromeMaxTextScale, 1.3);
  });
}
