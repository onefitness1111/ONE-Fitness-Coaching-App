import "dart:io";
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/data/models/client_record.dart";
import "package:onefitness/data/models/exercise_prescription.dart";
import "package:onefitness/data/models/nutrition_plan.dart";
import "package:onefitness/data/models/program_day.dart";
import "package:onefitness/data/models/saved_program.dart";
import "package:onefitness/data/providers/trainer_providers.dart";
import "package:onefitness/features/trainer/programs/adjust_with_ai.dart";
import "package:onefitness/features/trainer/programs/nutrition_builder_screen.dart";
import "package:onefitness/features/trainer/programs/program_builder_screen.dart";

class _Auth extends TrainerAuthNotifier {
  @override
  String? build() => "owner";
}

class _Records extends TrainerClientRecordsNotifier {
  _Records(this.data);
  final Map<String, ClientRecord> data;
  @override
  Map<String, ClientRecord> build() => data;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    AppColors.apply(AppPalette.dark);
    await _loadFont();
    workoutAdjustCall = ({required clientId, required instruction, required program}) async => {
          "ok": true,
          "status": "ok",
          "programDays": program["programDays"],
          "review": {
            "changed": [
              {
                "title": "Day 2 — Lower Body",
                "badge": "Edited",
                "before": ["60 minutes", "Walking lunge", "Front plank"],
                "after": ["45 minutes", "Leg Press", "Removed"],
              },
              {
                "title": "Day 5 — Upper Body",
                "badge": "New day",
                "before": ["Not in program"],
                "after": ["5 exercises · 45 min", "Dumbbell incline bench press"],
              },
            ],
            "unchanged": ["Day 1", "Day 3", "Day 4"],
          },
          "warnings": [],
          "refusals": [],
        };
    nutritionAdjustCall = ({required clientId, required instruction, required plan, required mealCatalog}) async => {
          "ok": true,
          "status": "ok",
          "plan": plan,
          "review": {
            "changed": [
              {
                "title": "Training Day Targets",
                "badge": "Edited",
                "before": ["Protein 150 g · 30%", "Carbs 215 g · 43%"],
                "after": ["Protein 180 g · 36%", "Carbs 185 g · 37%"],
              },
              {
                "title": "Breakfast",
                "badge": "Dairy removed",
                "before": ["Greek yogurt and berries", "25 g protein"],
                "after": ["Tofu scramble", "33 g protein"],
              },
            ],
            "unchanged": ["Dinner", "Rest Day Targets"],
          },
          "warnings": [],
          "refusals": [],
        };
  });

  testWidgets("adjust with AI screens with sample data", (tester) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const days = [
      ProgramDay(id: "d1", title: "Day 1 — Upper Body", exercises: [ExercisePrescription(id: "e1", name: "Bench press", sets: 3, reps: 10)]),
      ProgramDay(id: "d2", title: "Day 2 — Lower Body", exercises: [ExercisePrescription(id: "e2", name: "Walking lunge", sets: 3, reps: 10)]),
      ProgramDay(id: "d3", title: "Day 3 — Push", exercises: [ExercisePrescription(id: "e3", name: "Overhead press", sets: 3, reps: 8)]),
      ProgramDay(id: "d4", title: "Day 4 — Pull", exercises: [ExercisePrescription(id: "e4", name: "Barbell row", sets: 3, reps: 8)]),
    ];
    final record = ClientRecord(
      id: "alex",
      programDays: days,
      savedPrograms: [SavedProgram(id: "p1", name: "4-Day Strength Program", status: "draft", source: "ai", programDays: days)],
      nutrition: const NutritionPlan(
        trainingTargets: MacroTargets(calories: "2000", protein: "30", carbs: "43", fats: "27", water: "3"),
        restTargets: MacroTargets(calories: "1800", protein: "30", carbs: "40", fats: "30", water: "3"),
        breakfast: [NutritionMeal(id: "m1", name: "Greek yogurt and berries", calories: 437, protein: 25)],
      ),
    );

    await tester.pumpWidget(_frame(ProviderScope(
      overrides: [
        trainerAuthProvider.overrideWith(_Auth.new),
        trainerClientRecordsProvider.overrideWith(() => _Records({"alex": record})),
      ],
      child: const ProgramBuilderScreen(clientId: "alex"),
    ), key: const ValueKey("workout")));
    await tester.pump();
    expect(find.text("Adjust with AI"), findsOneWidget);
    await _save(tester, "/opt/cursor/artifacts/adjust-workout-entry.png");

    await tester.tap(find.text("Adjust with AI"));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key("adjust-instruction")), "Make Day 2 about 45 minutes, swap lunges for leg press, and add a fifth day for upper body");
    await tester.pump();
    await _save(tester, "/opt/cursor/artifacts/adjust-workout-instruction.png");

    await tester.tap(find.text("Preview changes"));
    await tester.pumpAndSettle();
    expect(find.text("Review changes"), findsOneWidget);
    await _save(tester, "/opt/cursor/artifacts/adjust-workout-review.png");

    await tester.pumpWidget(_frame(ProviderScope(
      overrides: [
        trainerAuthProvider.overrideWith(_Auth.new),
        trainerClientRecordsProvider.overrideWith(() => _Records({"alex": record})),
      ],
      child: NutritionBuilderScreen(clientId: "alex", existing: record.nutrition),
    ), key: const ValueKey("nutrition")));
    await tester.pump();
    await tester.ensureVisible(find.text("Adjust with AI"));
    await tester.pump();
    await _save(tester, "/opt/cursor/artifacts/adjust-nutrition-entry.png");

    await tester.ensureVisible(find.text("Adjust with AI"));
    await tester.pump();
    await tester.tap(find.text("Adjust with AI"));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key("adjust-instruction")), "Raise protein to 180 g and remove dairy from breakfast");
    await tester.ensureVisible(find.text("Preview changes"));
    await tester.tap(find.text("Preview changes"));
    await tester.pumpAndSettle();
    expect(find.text("Review changes"), findsOneWidget);
    await _save(tester, "/opt/cursor/artifacts/adjust-nutrition-review.png");
  });
}

Widget _frame(Widget body, {Key? key}) {
  final base = AppTheme.current;
  return MaterialApp(
    key: key,
    debugShowCheckedModeBanner: false,
    theme: base.copyWith(
      textTheme: base.textTheme.apply(fontFamily: "Inter"),
      primaryTextTheme: base.primaryTextTheme.apply(fontFamily: "Inter"),
    ),
    builder: (context, child) => RepaintBoundary(
      key: const Key("shot"),
      child: DefaultTextStyle.merge(
        style: const TextStyle(fontFamily: "Inter", decoration: TextDecoration.none),
        child: child ?? const SizedBox.shrink(),
      ),
    ),
    home: Scaffold(backgroundColor: AppColors.bg, body: body),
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
  final lucide = File("/home/ubuntu/.pub-cache/hosted/pub.dev/lucide_flutter-1.25.0/assets/lucide.ttf");
  if (lucide.existsSync()) {
    final icons = FontLoader("packages/lucide_flutter/LucideIcons");
    icons.addFont(Future.value(ByteData.sublistView(Uint8List.fromList(lucide.readAsBytesSync()))));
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
