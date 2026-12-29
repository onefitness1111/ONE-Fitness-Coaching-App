import "dart:io";
import "dart:typed_data";
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/live_log/live_log_store.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/core/utils/weight_logging_prefs.dart";
import "package:onefitness/data/models/client_record.dart";
import "package:onefitness/data/models/exercise_prescription.dart";
import "package:onefitness/data/models/program_day.dart";
import "package:onefitness/data/models/saved_program.dart";
import "package:onefitness/features/client/plans/exercise_set_grid.dart";
import "package:onefitness/features/client/plans/weight_logging_settings.dart";
import "package:onefitness/features/shared/session_logger_view.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    WeightLoggingStore.instance.debugReset(
      const WeightLoggingPrefs(barbell: BarbellLogMode.addedToBar),
    );
    await _loadFont();
  });

  testWidgets("sample EZ bar settings and workout logging shots", (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    for (final dark in [true, false]) {
      AppColors.apply(dark ? AppPalette.dark : AppPalette.light);
      final suffix = dark ? "dark" : "light";

      await _pump(tester, dark: dark, child: _settingsShot());
      expect(find.text("EZ bar weight"), findsOneWidget);
      expect(find.text("SAMPLE DATA — weight logging settings"), findsOneWidget);
      await _save(tester, "/opt/cursor/artifacts/ez_bar_settings_v3_$suffix.png");

      WeightLoggingStore.instance.debugReset(
        const WeightLoggingPrefs(unit: WeightUnit.kg, barbell: BarbellLogMode.addedToBar),
      );
      await _pump(tester, dark: dark, child: _settingsShot(kg: true));
      expect(find.text("20 lb · 9.1 kg"), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key("ez-bar-weight-custom")));
      await tester.pump();
      await _save(tester, "/opt/cursor/artifacts/ez_bar_settings_kg_v3_$suffix.png");

      WeightLoggingStore.instance.debugReset(
        const WeightLoggingPrefs(barbell: BarbellLogMode.addedToBar),
      );
      double? saved;
      await _pump(
        tester,
        dark: dark,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                "SAMPLE DATA — Eric Fernandez · EZ-bar curl · 30 lb added · saved total 50 lb",
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 12),
              ExerciseSetGrid(
                exercise: const ExercisePrescription(
                  id: "ez",
                  name: "EZ-bar curl",
                  sets: 3,
                  reps: 10,
                  rest: "60s",
                ),
                client: const ClientRecord(id: "eric"),
                sessionData: const {},
                onSetChange: (_, _, field, value) {
                  if (field == "weight") saved = value as double?;
                },
                dayId: "arms",
                coachLed: true,
              ),
            ],
          ),
        ),
      );
      await tester.enterText(find.byType(TextField).at(3), "30");
      await tester.pump();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      expect(saved, 50);
      await _save(tester, "/opt/cursor/artifacts/ez_bar_curl_add_30_v3_$suffix.png");

      await _pump(
        tester,
        dark: dark,
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  "SAMPLE DATA — coach logging Eric Fernandez · Arms",
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ),
            Expanded(
              child: SessionLoggerView(
          client: ClientRecord(
            id: "eric",
            savedPrograms: [
              SavedProgram(
                id: "prog",
                name: "Eric - (5) per week",
                status: "active",
                programDays: [
                  ProgramDay(
                    id: "d1",
                    title: "Arms",
                    exercises: const [
                      ExercisePrescription(id: "ez", name: "EZ-bar curl", sets: 3, reps: 10),
                    ],
                  ),
                ],
              ),
            ],
          ),
          loggedBy: "coach",
          liveSync: false,
          logStore: LiveLogStore(),
          onSave: (_) async {},
              ),
            ),
          ],
        ),
      );
      await tester.tap(find.text("Start workout"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key("weight-logging-settings-workout")), findsOneWidget);
      await _save(tester, "/opt/cursor/artifacts/ez_bar_workout_gear_v3_$suffix.png");

      await tester.tap(find.byKey(const Key("weight-logging-settings-workout")));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text("Weight logging"), findsOneWidget);
      expect(find.text("EZ bar weight"), findsOneWidget);
      await _save(tester, "/opt/cursor/artifacts/ez_bar_workout_settings_sheet_v3_$suffix.png");
    }
  });
}

Widget _settingsShot({bool kg = false}) {
  return Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Text(
          kg
              ? "SAMPLE DATA — weight logging settings · kg"
              : "SAMPLE DATA — weight logging settings",
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      Expanded(
        child: WeightLoggingSettingsSheet(store: WeightLoggingStore.instance),
      ),
    ],
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required bool dark,
  required Widget child,
}) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.pumpWidget(_frame(dark: dark, child: child));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Widget _frame({required bool dark, required Widget child}) {
  final brightness = dark ? Brightness.dark : Brightness.light;
  final base = AppTheme.themeFor(dark ? ThemeMode.dark : ThemeMode.light, brightness);
  return ProviderScope(
    child: RepaintBoundary(
      key: const Key("shot"),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: base.copyWith(
          textTheme: base.textTheme.apply(fontFamily: "Inter"),
          primaryTextTheme: base.primaryTextTheme.apply(fontFamily: "Inter"),
          chipTheme: base.chipTheme.copyWith(
            labelStyle: TextStyle(
              color: AppColors.txt,
              fontFamily: "Inter",
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
          ),
        ),
        home: Scaffold(
          backgroundColor: AppColors.bg,
          body: child,
        ),
      ),
    ),
  );
}

Future<void> _loadFont() async {
  const files = [
    "/usr/share/fonts/truetype/macos/Inter-Regular.ttf",
    "/usr/share/fonts/truetype/macos/Inter-Medium.ttf",
    "/usr/share/fonts/truetype/macos/Inter-SemiBold.ttf",
    "/usr/share/fonts/truetype/macos/Inter-Bold.ttf",
  ];
  final inter = FontLoader("Inter");
  var any = false;
  for (final path in files) {
    final file = File(path);
    if (!file.existsSync()) continue;
    any = true;
    inter.addFont(Future.value(ByteData.sublistView(Uint8List.fromList(file.readAsBytesSync()))));
  }
  if (any) await inter.load();
  final lucide = File(
    "/home/ubuntu/.pub-cache/hosted/pub.dev/lucide_flutter-1.25.0/assets/lucide.ttf",
  );
  if (lucide.existsSync()) {
    final icons = FontLoader("packages/lucide_flutter/LucideIcons");
    icons.addFont(
      Future.value(ByteData.sublistView(Uint8List.fromList(lucide.readAsBytesSync()))),
    );
    await icons.load();
  }
}

Future<void> _save(WidgetTester tester, String path) async {
  await tester.pump();
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key("shot")));
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 1));
  if (image == null) return;
  final bytes = await tester.runAsync(() => image.toByteData(format: ui.ImageByteFormat.png));
  if (bytes == null) return;
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes.buffer.asUint8List());
}
