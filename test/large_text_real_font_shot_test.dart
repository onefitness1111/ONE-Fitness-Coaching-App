import "dart:io";
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:shared_preferences/shared_preferences.dart";

import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/core/utils/date_utils.dart";
import "package:onefitness/data/models/availability_block.dart";
import "package:onefitness/data/models/client_plan.dart";
import "package:onefitness/data/models/tour_step.dart";
import "package:onefitness/data/models/trainer.dart";
import "package:onefitness/data/providers/client_providers.dart";
import "package:onefitness/data/providers/platform_settings_provider.dart";
import "package:onefitness/data/providers/trainer_providers.dart";
import "package:onefitness/features/client/booking/date_strip.dart";
import "package:onefitness/features/client/shell/client_shell.dart";
import "package:onefitness/features/client/shell/client_shell_state.dart";
import "package:onefitness/features/trainer/shell/trainer_shell.dart";
import "package:onefitness/features/trainer/shell/trainer_shell_state.dart";

/// Real-font screenshots at text scale 2.0. Sample data only.
///
/// Widget tests otherwise paint the Ahem block font, which the owner cannot
/// read. [loadAppFonts] registers Montserrat, Lucide, and Material Icons.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets("real-font large-text screenshots", (tester) async {
    await tester.runAsync(loadAppFonts);
    SharedPreferences.setMockInitialValues({});
    final originalOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains("overflowed")) return;
      originalOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = originalOnError);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final prefix = Platform.environment["SHOT_PREFIX"] ?? "after";
    final sampleTuesday = _nextOrTodayTuesday();

    Future<void> shot(String name) async {
      await tester.pump();
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key("shot")));
      final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2));
      final bytes = await tester.runAsync(() => image!.toByteData(format: ui.ImageByteFormat.png));
      File("/opt/cursor/artifacts/$prefix-$name.png")
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes!.buffer.asUint8List());
    }

    Widget framed({required bool dark, required Widget home}) {
      final base = AppTheme.themeFor(dark ? ThemeMode.dark : ThemeMode.light, dark ? Brightness.dark : Brightness.light);
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: base.copyWith(
          textTheme: base.textTheme.apply(fontFamily: "Montserrat"),
          primaryTextTheme: base.primaryTextTheme.apply(fontFamily: "Montserrat"),
        ),
        builder: (context, child) => DefaultTextStyle.merge(
          style: const TextStyle(fontFamily: "Montserrat", decoration: TextDecoration.none),
          child: child ?? const SizedBox.shrink(),
        ),
        home: home,
      );
    }

    AppColors.apply(AppPalette.light);
    final client = ProviderContainer();
    addTearDown(client.dispose);
    client.read(waiversProvider.notifier).setAll(const []);
    client.read(earnedBadgesProvider.notifier).setAll(const []);
    client.read(clientRecordProvider.notifier).update(
          (r) => r.copyWith(tourSeenDashboard: true, tourSeenDrawer: true),
        );
    client.read(clientInfoProvider.notifier).update(
          (c) => c.copyWith(
            name: "Eric",
            plans: [
              ...c.plans,
              const ClientPlanEnrollment(planId: "oneonone-package", status: "active", startDate: "2026-06-01"),
            ],
          ),
        );
    client.read(trainersProvider.notifier).setAll([
      Trainer(
        id: "chris",
        name: "Chris",
        coachName: "Coach Chris",
        locationName: "Enrich Fitness Burbank",
        availability: const [
          AvailabilityBlock(
            sessionType: "semi-private",
            discipline: "personal-training",
            byDay: {
              0: [420, 480, 600, 660, 780],
              1: [420, 480, 600, 660, 780],
              2: [420, 480, 600, 660, 780],
              3: [420, 480, 600, 660, 780],
              4: [420, 480, 600, 660, 780],
              5: [420, 480, 600, 660, 780],
              6: [420, 480, 600, 660, 780],
            },
          ),
        ],
        unavailability: [
          TrainerUnavailability(
            id: "off",
            startDate: sampleTuesday,
            endDate: sampleTuesday,
            reason: "Off",
            allDay: false,
            startMin: 13 * 60,
            endMin: 14 * 60 + 30,
          ),
        ],
      ),
    ]);
    client.read(platformSettingsProvider.notifier).update(
          (s) => s.copyWith(
            offeredSessionTypes: const ["semi-private", "one-on-one"],
            offeredDisciplines: const ["personal-training", "boxing"],
          ),
        );
    client.read(pendingBookingTargetProvider.notifier).set(BookingTarget(initialDate: sampleTuesday));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: client,
        child: framed(
          dark: false,
          home: const _SampleFrame(child: ClientShell()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await shot("dashboard-light-2x-sample");

    client.read(clientScreenProvider.notifier).go("booking");
    await tester.pumpAndSettle();
    final strip = find.byType(DateStrip);
    if (strip.evaluate().isNotEmpty) {
      await tester.scrollUntilVisible(strip, 240, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
    }
    await shot("booking-light-2x-sample");

    AppColors.apply(AppPalette.dark);
    await StaffTour.markSeen("owner", "owner-home");
    await StaffTour.markSeen("owner", "owner-menu");
    final owner = ProviderContainer();
    addTearDown(owner.dispose);
    owner.read(trainerAuthProvider.notifier).signIn("owner");
    owner.read(trainerModeProvider.notifier).reset();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: owner,
        child: framed(
          dark: true,
          home: const _SampleFrame(child: TrainerShell()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    owner.read(trainerModeProvider.notifier).go("schedule");
    await tester.pumpAndSettle();
    await shot("owner-schedule-dark-2x-sample");
  });
}

class _SampleFrame extends StatelessWidget {
  const _SampleFrame({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      key: const Key("shot"),
      child: Column(
        children: [
          Material(
            color: AppColors.gold,
            child: SafeArea(
              bottom: false,
              child: SizedBox(
                width: double.infinity,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    "SAMPLE DATA",
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: "Montserrat",
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                      color: AppColors.onGold,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

String _nextOrTodayTuesday() {
  final now = DateTime.now();
  final delta = (DateTime.tuesday - now.weekday + 7) % 7;
  final day = DateTime(now.year, now.month, now.day).add(Duration(days: delta == 0 ? 7 : delta));
  return isoDate(day);
}

Future<ByteData> _fontBytes(String path) async {
  final file = File(path);
  if (file.existsSync()) {
    return ByteData.sublistView(await file.readAsBytes());
  }
  return rootBundle.load(path);
}

/// Loads the same faces the app ships: Montserrat plus icon fonts.
Future<void> loadAppFonts() async {
  Future<void> loadFamily(String family, List<String> paths) async {
    final loader = FontLoader(family);
    var added = 0;
    for (final path in paths) {
      try {
        loader.addFont(_fontBytes(path));
        added++;
      } catch (_) {}
    }
    if (added > 0) await loader.load();
  }

  await loadFamily("Montserrat", const [
    "assets/fonts/Montserrat-Regular.ttf",
    "assets/fonts/Montserrat-Medium.ttf",
    "assets/fonts/Montserrat-SemiBold.ttf",
    "assets/fonts/Montserrat-Bold.ttf",
  ]);

  final lucide = <String>[
    "packages/lucide_flutter/assets/lucide.ttf",
    if (Directory("/home/ubuntu/.pub-cache/hosted/pub.dev").existsSync())
      ...Directory("/home/ubuntu/.pub-cache/hosted/pub.dev")
          .listSync()
          .whereType<Directory>()
          .where((dir) => dir.path.contains("lucide_flutter-"))
          .map((dir) => "${dir.path}/assets/lucide.ttf"),
  ];
  await loadFamily("LucideIcons", lucide);
  await loadFamily("packages/lucide_flutter/LucideIcons", lucide);

  await loadFamily("MaterialIcons", const [
    "fonts/MaterialIcons-Regular.otf",
    "/home/ubuntu/flutter-sdk/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf",
  ]);
}
