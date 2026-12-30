import "dart:io";

import "package:flutter/material.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/programs/program_adjust.dart";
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
  _Auth(this.who);
  final String who;
  @override
  String? build() => who;
}

class _Records extends TrainerClientRecordsNotifier {
  _Records(this.data);
  final Map<String, ClientRecord> data;
  @override
  Map<String, ClientRecord> build() => data;
}

const _day1 = ProgramDay(
  id: "d1",
  title: "Day 1 — Upper Body",
  exercises: [ExercisePrescription(id: "e1", name: "Bench press", exerciseId: "bp", sets: 3, reps: 10, rest: "90s")],
);
const _day2 = ProgramDay(
  id: "d2",
  title: "Day 2 — Lower Body",
  exercises: [
    ExercisePrescription(id: "e2", name: "Walking lunge", exerciseId: "wl", sets: 3, reps: 10, rest: "60s"),
    ExercisePrescription(id: "e3", name: "Barbell back squat", exerciseId: "sq", sets: 4, reps: 8, weight: "135", rest: "2m"),
  ],
);

ClientRecord _record() => const ClientRecord(
      id: "alex",
      programDays: [_day1, _day2],
      savedPrograms: [
        SavedProgram(id: "p1", name: "4-Day Strength Program", status: "draft", source: "ai", programDays: [_day1, _day2]),
      ],
      nutrition: NutritionPlan(
        trainingTargets: MacroTargets(calories: "2000", protein: "30", carbs: "43", fats: "27", water: "3"),
        restTargets: MacroTargets(calories: "1800", protein: "30", carbs: "40", fats: "30", water: "3"),
      ),
    );

Widget _app(Widget child, {required String auth}) {
  return ProviderScope(
    key: ValueKey(auth),
    overrides: [
      trainerAuthProvider.overrideWith(() => _Auth(auth)),
      trainerClientRecordsProvider.overrideWith(() => _Records({"alex": _record()})),
    ],
    child: MaterialApp(
      theme: AppTheme.themeFor(ThemeMode.dark, Brightness.dark),
      home: Scaffold(body: child),
    ),
  );
}

Map<String, dynamic> _workoutPreview() => {
      "ok": true,
      "status": "ok",
      "programDays": [
        {
          "id": "d1",
          "title": "Day 1 — Upper Body",
          "kind": "committed",
          "exercises": [
            {"id": "e1", "name": "Bench press", "exerciseId": "bp", "sets": 3, "reps": 10, "rest": "90s"},
          ],
        },
        {
          "id": "d2",
          "title": "Day 2 — Lower Body",
          "kind": "committed",
          "minutes": 45,
          "exercises": [
            {"id": "e2", "name": "Leg Press", "exerciseId": "lp", "sets": 3, "reps": 10, "rest": "60s"},
            {"id": "e3", "name": "Barbell back squat", "exerciseId": "sq", "sets": 4, "reps": 8, "weight": "135", "rest": "2m"},
          ],
        },
      ],
      "review": {
        "changed": [
          {
            "title": "Day 2 — Lower Body",
            "badge": "Edited",
            "before": ["60 minutes", "Walking lunge"],
            "after": ["45 minutes", "Leg Press"],
          },
        ],
        "unchanged": ["Day 1 — Upper Body"],
      },
      "warnings": ["Session length is being changed from the usual programming default. Review the new duration before applying."],
      "refusals": [],
    };

void main() {
  setUp(() {
    AppColors.apply(AppPalette.dark);
    workoutAdjustCall = ({required clientId, required instruction, required program}) async => _workoutPreview();
    nutritionAdjustCall = ({required clientId, required instruction, required plan, required mealCatalog}) async => {
          "ok": true,
          "status": "ok",
          "plan": {
            ...plan,
            "targets": {
              "training": {"calories": "2000", "protein": "36", "carbs": "37", "fats": "27", "water": "3"},
              "rest": plan["targets"]?["rest"] ?? {"calories": "1800", "protein": "30", "carbs": "40", "fats": "30", "water": "3"},
            },
          },
          "review": {
            "changed": [
              {
                "title": "Training Day Targets",
                "badge": "Edited",
                "before": ["Protein 30%"],
                "after": ["Protein 180 g · 36%"],
              },
            ],
            "unchanged": ["Dinner", "Rest Day Targets"],
          },
          "warnings": [],
          "refusals": [],
        };
  });

  test("fingerprint changes when a day is edited, and a conflict is detected", () {
    final before = workoutAdjustFingerprint(name: "Program", days: const [_day1, _day2]);
    final after = workoutAdjustFingerprint(
      name: "Program",
      days: [
        _day1,
        _day2.copyWith(title: "Day 2 — Legs"),
      ],
    );
    expect(before, isNot(after));
    expect(programChangedUnderPreview(previewFingerprint: before, currentFingerprint: after), isTrue);
    expect(programChangedUnderPreview(previewFingerprint: before, currentFingerprint: before), isFalse);
  });

  test("missing backend errors stay graceful and do not mention a write", () {
    expect(adjustErrorText(Exception("Requested function was not found")), adjustUnavailableText);
    expect(adjustUnavailableText, contains("Nothing was changed"));
  });

  test("owner-only guards sit on the editors and the server functions", () {
    final workout = File("lib/features/trainer/programs/program_builder_screen.dart").readAsStringSync();
    final nutrition = File("lib/features/trainer/programs/nutrition_builder_screen.dart").readAsStringSync();
    expect(workout, contains("if (isOwner)"));
    expect(workout, contains("AdjustWithAiEntry"));
    expect(nutrition, contains("if (isOwner && clientId != null)"));
    expect(nutrition, contains("AdjustWithAiEntry"));
    for (final path in [
      "supabase/functions/adjust-ai-workout-program/index.ts",
      "supabase/functions/adjust-ai-nutrition-program/index.ts",
    ]) {
      expect(File(path).readAsStringSync(), contains('callerProfile?.role !== "owner"'), reason: path);
    }
  });

  testWidgets("the owner sees Adjust with AI on the workout editor; a coach does not", (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const ProgramBuilderScreen(clientId: "alex"), auth: "owner"));
    await tester.pump();
    expect(find.text("Adjust with AI"), findsOneWidget);
    expect(find.text("Owner only"), findsOneWidget);

    await tester.pumpWidget(_app(const ProgramBuilderScreen(clientId: "alex"), auth: "coach-1"));
    await tester.pump();
    expect(find.text("Adjust with AI"), findsNothing);
    expect(find.textContaining("AI"), findsNothing);
  });

  testWidgets("the owner sees Adjust with AI above Training Day Targets; a coach does not", (tester) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(NutritionBuilderScreen(clientId: "alex", existing: _record().nutrition), auth: "owner"));
    await tester.pump();
    await tester.ensureVisible(find.text("Adjust with AI"));
    expect(find.text("Adjust with AI"), findsOneWidget);
    expect(find.text("TRAINING DAY TARGETS"), findsOneWidget);

    await tester.pumpWidget(_app(NutritionBuilderScreen(clientId: "alex", existing: _record().nutrition), auth: "coach-1"));
    await tester.pump();
    expect(find.text("Adjust with AI"), findsNothing);
  });

  testWidgets("preview, apply, undo, and discard stay on the workout editor", (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const ProgramBuilderScreen(clientId: "alex"), auth: "owner"));
    await tester.pump();
    await tester.tap(find.text("Adjust with AI"));
    await tester.pumpAndSettle();
    expect(find.text("What would you like to change?"), findsOneWidget);

    await tester.enterText(find.byKey(const Key("adjust-instruction")), "Make Day 2 about 45 minutes and swap lunges for leg press");
    await tester.tap(find.text("Preview changes"));
    await tester.pumpAndSettle();
    expect(find.text("Review changes"), findsOneWidget);
    expect(find.text("Day 2 — Lower Body"), findsWidgets);
    expect(find.text("Apply changes"), findsOneWidget);

    await tester.tap(find.text("Discard"));
    await tester.pumpAndSettle();
    expect(find.text("Day 2 — Lower Body"), findsOneWidget);
    expect(find.text("Undo"), findsNothing);

    await tester.tap(find.text("Adjust with AI"));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key("adjust-instruction")), "Make Day 2 about 45 minutes and swap lunges for leg press");
    await tester.tap(find.text("Preview changes"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Apply changes"));
    await tester.pumpAndSettle();
    expect(find.text("Undo"), findsOneWidget);
    await tester.tap(find.text("Day 2 — Lower Body"));
    await tester.pumpAndSettle();
    expect(find.text("Leg Press"), findsOneWidget);

    await tester.tap(find.text("All days"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Undo"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Day 2 — Lower Body"));
    await tester.pumpAndSettle();
    expect(find.text("Walking lunge"), findsOneWidget);
    expect(find.text("Leg Press"), findsNothing);
  });

  testWidgets("keep adjusting stacks on the preview instead of the original program", (tester) async {
    var calls = 0;
    workoutAdjustCall = ({required clientId, required instruction, required program}) async {
      calls += 1;
      final days = program["programDays"] as List;
      if (calls == 2) {
        expect(days[1]["exercises"][0]["name"], "Leg Press");
      }
      return _workoutPreview();
    };
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const ProgramBuilderScreen(clientId: "alex"), auth: "owner"));
    await tester.pump();
    await tester.tap(find.text("Adjust with AI"));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key("adjust-instruction")), "Swap lunges");
    await tester.tap(find.text("Preview changes"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Keep adjusting"));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key("adjust-instruction")), "Shorten it further");
    await tester.tap(find.text("Preview changes"));
    await tester.pumpAndSettle();
    expect(calls, 2);
  });
}
