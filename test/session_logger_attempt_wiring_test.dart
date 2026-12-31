import "package:flutter/material.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/live_log/live_log_store.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/data/models/client_record.dart";
import "package:onefitness/data/models/exercise_prescription.dart";
import "package:onefitness/data/models/program_day.dart";
import "package:onefitness/data/models/saved_program.dart";
import "package:onefitness/features/shared/session_logger_view.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  setUp(() {
    AppColors.apply(AppPalette.dark);
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets("opening a second day on the real logger replaces the first day's session", (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
        home: Scaffold(
          body: SessionLoggerView(
            initialDayId: "day-1",
            client: ClientRecord(
              id: "person",
              savedPrograms: [
                SavedProgram(
                  id: "prog",
                  name: "Strength",
                  status: "active",
                  programDays: [
                    ProgramDay(
                      id: "day-1",
                      title: "Push",
                      exercises: const [ExercisePrescription(id: "e1", name: "Bench Press", sets: 1, reps: 8)],
                    ),
                    ProgramDay(
                      id: "day-2",
                      title: "Pull",
                      exercises: const [ExercisePrescription(id: "e2", name: "Row", sets: 1, reps: 8)],
                    ),
                  ],
                ),
              ],
            ),
            loggedBy: "client",
            loggedByName: "Alex",
            liveSync: false,
            offerBoxingTimer: false,
            logStore: LiveLogStore(),
            onSave: (_) async {},
          ),
        ),
      ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text("Bench Press"), findsWidgets);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: SessionLoggerView(
              key: const ValueKey("day-2"),
              initialDayId: "day-2",
              client: ClientRecord(
                id: "person",
                savedPrograms: [
                  SavedProgram(
                    id: "prog",
                    name: "Strength",
                    status: "active",
                    programDays: [
                      ProgramDay(
                        id: "day-1",
                        title: "Push",
                        exercises: const [ExercisePrescription(id: "e1", name: "Bench Press", sets: 1, reps: 8)],
                      ),
                      ProgramDay(
                        id: "day-2",
                        title: "Pull",
                        exercises: const [ExercisePrescription(id: "e2", name: "Row", sets: 1, reps: 8)],
                      ),
                    ],
                  ),
                ],
              ),
              loggedBy: "client",
              loggedByName: "Alex",
              liveSync: false,
              offerBoxingTimer: false,
              logStore: LiveLogStore(),
              onSave: (_) async {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text("Row"), findsWidgets);
    expect(find.text("Bench Press"), findsNothing);
  });
}
