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
}) {
  return WorkoutLogEntry(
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
}

void main() {
  test("same day and exact name still win over an older program", () {
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "old",
          date: "2026-11-06",
          dayId: "push-old",
          exercise: "Barbell flat bench press",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 155),
          ],
        ),
        _log(
          id: "now",
          date: "2026-12-20",
          dayId: "push-now",
          exercise: "Barbell flat bench press",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 6, completedWeight: 135),
          ],
        ),
      ],
    );
    final last = getLastSetData(client, "Barbell flat bench press", 1, "push-now");
    expect(last.weight, 135);
    expect(last.reps, 6);
  });

  test("a new program day carries the last exact-name set from any program", () {
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "row",
          date: "2026-11-17",
          dayId: "old-pull",
          exercise: "Barbell bent-over row",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 450),
          ],
        ),
      ],
    );
    final last = getLastSetData(client, "Barbell bent-over row", 1, "pull-now");
    expect(last.reps, 8);
    expect(last.weight, 450);
  });

  test("library id matches before a later rename, then exact name", () {
    final client = ClientRecord(
      id: "c",
      programDays: [
        ProgramDay(
          id: "pull-now",
          title: "Pull",
          exercises: [
            ExercisePrescription(
              id: "rx-row",
              name: "Barbell bent-over row",
              exerciseId: "ex-barbell-bent-over-row",
            ),
          ],
        ),
      ],
      workoutLogs: [
        _log(
          id: "renamed",
          date: "2026-11-17",
          dayId: "old-pull",
          exercise: "Bent over row",
          exerciseId: "ex-barbell-bent-over-row",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 450),
          ],
        ),
      ],
    );
    final last = getLastSetData(client, "Barbell bent-over row", 1, "pull-now");
    expect(last.reps, 8);
    expect(last.weight, 450);
  });

  test("null reps and null weight are skipped per field", () {
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "earlier",
          date: "2026-11-06",
          dayId: "push-old",
          exercise: "Barbell flat bench press",
          loggedAt: "2026-11-06T12:41:00",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 135),
          ],
        ),
        _log(
          id: "later",
          date: "2026-11-06",
          dayId: "push-old",
          exercise: "Barbell flat bench press",
          loggedAt: "2026-11-06T12:43:00",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedWeight: 155),
          ],
        ),
      ],
    );
    final last = getLastSetData(client, "Barbell flat bench press", 1, "push-now");
    expect(last.weight, 155);
    expect(last.reps, 8);
  });

  test("a different exercise name does not carry over", () {
    final client = ClientRecord(
      id: "c",
      savedPrograms: [
        SavedProgram(
          id: "p",
          name: "Strength",
          programDays: [
            ProgramDay(
              id: "push-now",
              title: "Push",
              exercises: [
                ExercisePrescription(id: "rx", name: "Incline press", exerciseId: "ex-incline"),
              ],
            ),
          ],
        ),
      ],
      workoutLogs: [
        _log(
          id: "bench",
          date: "2026-11-06",
          dayId: "push-old",
          exercise: "Barbell flat bench press",
          exerciseId: "ex-bench",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 155),
          ],
        ),
      ],
    );
    final last = getLastSetData(client, "Incline press", 1, "push-now");
    expect(last.weight, 0);
    expect(last.reps, 0);
  });

  test("a new extra set suggests the closest earlier completed set", () {
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "prior",
          date: "2026-11-06",
          dayId: "push-now",
          exercise: "Barbell flat bench press",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 135),
            LoggedSet(setNum: 2, completed: true, completedReps: 8, completedWeight: 145),
            LoggedSet(setNum: 3, completed: true, completedReps: 6, completedWeight: 155),
          ],
        ),
      ],
    );
    final last = getLastSetData(client, "Barbell flat bench press", 4, "push-now");
    expect(last.weight, 155);
    expect(last.reps, 6);
  });

  test("an older exact set wins over a newer earlier set", () {
    final client = ClientRecord(
      id: "c",
      workoutLogs: [
        _log(
          id: "older",
          date: "2026-11-01",
          dayId: "push-now",
          exercise: "Barbell flat bench press",
          loggedAt: "2026-11-01T12:00:00",
          sets: const [
            LoggedSet(setNum: 4, completed: true, completedReps: 5, completedWeight: 185),
          ],
        ),
        _log(
          id: "newer",
          date: "2026-11-06",
          dayId: "push-now",
          exercise: "Barbell flat bench press",
          loggedAt: "2026-11-06T12:00:00",
          sets: const [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 135),
            LoggedSet(setNum: 3, completed: true, completedReps: 6, completedWeight: 155),
          ],
        ),
      ],
    );
    final last = getLastSetData(client, "Barbell flat bench press", 4, "push-now");
    expect(last.weight, 185);
    expect(last.reps, 5);
  });
}
