import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/utils/program_utils.dart";
import "package:onefitness/data/models/client_record.dart";
import "package:onefitness/data/models/exercise_prescription.dart";
import "package:onefitness/data/models/program_day.dart";
import "package:onefitness/data/models/saved_program.dart";
import "package:onefitness/data/models/workout_log.dart";

WorkoutLogEntry _log({
  required String id,
  required String date,
  required String dayId,
  required String exercise,
  String? exerciseId,
  required List<LoggedSet> sets,
  String? loggedAt,
}) =>
    WorkoutLogEntry(
      id: id,
      date: date,
      programId: "prog",
      programName: "Program",
      dayId: dayId,
      dayTitle: dayId,
      loggedAt: loggedAt ?? "${date}T12:00:00",
      exercises: [
        LoggedExercise(name: exercise, exerciseId: exerciseId, sets: sets),
      ],
    );

void main() {
  test("no-watch history still recalls the last completed set", () {
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "phone-only",
          date: "2026-12-01",
          dayId: "push",
          exercise: "Bench",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 135),
          ],
        ),
      ],
    );
    final last = getLastSetData(client, "Bench", 1, "push");
    expect(last.weight, 135);
    expect(last.reps, 8);
  });

  test("an offline phone save without set timestamps still recalls", () {
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "offline",
          date: "2026-12-02",
          dayId: "push",
          exercise: "Bench",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 6, completedWeight: 145),
          ],
        ),
      ],
    );
    expect(getLastSetData(client, "Bench", 1, "push").weight, 145);
  });

  test("old history without exercise ids still matches by name", () {
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "old",
          date: "2025-01-01",
          dayId: "push",
          exercise: "Bench",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 5, completedWeight: 115),
          ],
        ),
      ],
    );
    expect(getLastSetData(client, "Bench", 1, "push").weight, 115);
  });

  test("a coach swap recalls the replacement exercise, not the original", () {
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "swap",
          date: "2026-12-03",
          dayId: "push",
          exercise: "Dumbbell bench press",
          exerciseId: "db-bench",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 10, completedWeight: 50),
          ],
        ),
      ],
    );
    expect(getLastSetData(client, "Dumbbell bench press", 1, "push", exerciseId: "db-bench").weight, 50);
    expect(getLastSetData(client, "Bench", 1, "push").weight, 0);
  });

  test("a new program extra set uses the closest earlier completed set", () {
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "prior",
          date: "2026-12-04",
          dayId: "push",
          exercise: "Bench",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 135),
            LoggedSet(setNum: 2, completed: true, completedReps: 8, completedWeight: 145),
            LoggedSet(setNum: 3, completed: true, completedReps: 6, completedWeight: 155),
          ],
        ),
      ],
    );
    final last = getLastSetData(client, "Bench", 4, "push");
    expect(last.weight, 155);
    expect(last.reps, 6);
  });

  test("one completed set finishes the day the same way the iPhone does", () {
    final days = [
      const ProgramDay(id: "push", title: "Push", exercises: [
        ExercisePrescription(id: "bench", name: "Bench", sets: 3, reps: 8),
      ]),
      const ProgramDay(id: "pull", title: "Pull", exercises: []),
    ];
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "one",
          date: "2026-12-30",
          dayId: "push",
          exercise: "Bench",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 135),
          ],
        ),
      ],
    );
    expect(workoutLogHasCompletedWork(client.workoutLogs.single), isTrue);
    expect(getCurrentCycleCompletedDays(client, days), contains("push"));
    final program = SavedProgram(id: "prog", name: "P", status: "active", programDays: days);
    expect(program.programDays.length, 2);
  });
}
