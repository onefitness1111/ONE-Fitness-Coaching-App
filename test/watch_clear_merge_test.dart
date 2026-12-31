import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/watch/watch_log_merge.dart";
import "package:onefitness/data/models/workout_log.dart";

void main() {
  test("a newer intentional clear replaces the older set", () {
    final older = WorkoutLogEntry(
      id: "a",
      date: "2026-12-30",
      programId: "p",
      programName: "P",
      dayId: "push",
      dayTitle: "Push",
      exercises: [
        const LoggedExercise(
          name: "Bench",
          sets: [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 135, setLoggedAt: "2026-12-30T12:00:00Z"),
          ],
        ),
      ],
    );
    final cleared = WorkoutLogEntry(
      id: "a",
      date: "2026-12-30",
      programId: "p",
      programName: "P",
      dayId: "push",
      dayTitle: "Push",
      exercises: [
        const LoggedExercise(
          name: "Bench",
          sets: [
            LoggedSet(
              setNum: 1,
              completed: false,
              setLoggedAt: "2026-12-30T12:05:00Z",
              repsAt: "2026-12-30T12:05:00Z",
              weightAt: "2026-12-30T12:05:00Z",
              clearedFields: ["completedReps", "completedWeight"],
            ),
          ],
        ),
      ],
    );
    final merged = mergeWatchLogs(older, cleared);
    expect(merged.exercises.single.sets.single.completedReps, isNull);
    expect(merged.exercises.single.sets.single.completed, isFalse);
  });

  test("an unstamped blank placeholder does not clear the older set", () {
    final older = WorkoutLogEntry(
      id: "a",
      date: "2026-12-30",
      programId: "p",
      programName: "P",
      dayId: "push",
      dayTitle: "Push",
      exercises: [
        const LoggedExercise(
          name: "Bench",
          sets: [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, setLoggedAt: "2026-12-30T12:00:00Z"),
          ],
        ),
      ],
    );
    final placeholder = WorkoutLogEntry(
      id: "a",
      date: "2026-12-30",
      programId: "p",
      programName: "P",
      dayId: "push",
      dayTitle: "Push",
      exercises: [
        const LoggedExercise(name: "Bench", sets: [LoggedSet(setNum: 1)]),
      ],
    );
    final merged = mergeWatchLogs(older, placeholder);
    expect(merged.exercises.single.sets.single.completedReps, 8);
  });
}
