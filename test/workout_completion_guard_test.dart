import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/utils/program_utils.dart";
import "package:onefitness/data/models/client_record.dart";
import "package:onefitness/data/models/workout_log.dart";

void main() {
  test("a zero-volume log is not a completed workout", () {
    const log = WorkoutLogEntry(
      id: "w1",
      date: "2026-12-20",
      programId: "p",
      programName: "Strength",
      dayId: "d1",
      dayTitle: "Day 1",
      exercises: [
        LoggedExercise(
          name: "Squat",
          sets: [LoggedSet(setNum: 1, completed: true, completedWeight: 0, completedReps: 0)],
        ),
      ],
    );
    expect(workoutLogHasCompletedWork(log), isFalse);
  });

  test("a boxing log with zero rounds is not complete", () {
    const log = WorkoutLogEntry(
      id: "w2",
      date: "2026-12-20",
      programId: "p",
      programName: "Boxing",
      dayId: "d1",
      dayTitle: "Day 1",
      exercises: [
        LoggedExercise(name: "Jab", roundsPlanned: 3, roundsCompleted: 0),
      ],
    );
    expect(workoutLogHasCompletedWork(log), isFalse);
  });

  test("a zero-volume workout is not labeled a PR", () {
    final client = ClientRecord(
      id: "c1",
      workoutLogs: [
        const WorkoutLogEntry(
          id: "old",
          date: "2026-12-01",
          programId: "p",
          programName: "Strength",
          dayId: "d1",
          dayTitle: "Day 1",
          loggedAt: "2026-12-01T10:00:00Z",
          exercises: [
            LoggedExercise(
              name: "Squat",
              sets: [LoggedSet(setNum: 1, completed: true, completedWeight: 100, completedReps: 5)],
            ),
          ],
        ),
        const WorkoutLogEntry(
          id: "empty",
          date: "2026-12-08",
          programId: "p",
          programName: "Strength",
          dayId: "d1",
          dayTitle: "Day 1",
          loggedAt: "2026-12-08T10:00:00Z",
          exercises: [
            LoggedExercise(
              name: "Squat",
              sets: [LoggedSet(setNum: 1, completed: true, completedWeight: 140, completedReps: 0)],
            ),
          ],
        ),
      ],
    );
    final cards = workoutHistory(client);
    final empty = cards.firstWhere((c) => c.id == "empty");
    expect(empty.volume, 0);
    expect(empty.pr, isFalse);
  });
}
