import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/watch/watch_log_merge.dart";
import "package:onefitness/data/models/workout_log.dart";

WorkoutLogEntry _entry({
  required String id,
  required List<LoggedExercise> exercises,
  bool watchShared = true,
}) =>
    WorkoutLogEntry(
      id: id,
      date: "2026-12-30",
      programId: "prog",
      programName: "P",
      dayId: "push",
      dayTitle: "Push",
      exercises: exercises,
      loggedAt: "2026-12-30T12:04:00Z",
      watchShared: watchShared,
    );

void main() {
  test("watch finish keeps the watch log id and the watch sets", () {
    final watch = _entry(
      id: "attempt-1",
      exercises: [
        const LoggedExercise(
          name: "Bench",
          sets: [
            LoggedSet(
              setNum: 1,
              completed: true,
              completedReps: 8,
              completedWeight: 135,
              setLoggedAt: "2026-12-30T12:00:00.250Z",
              firstSideReps: 8,
              otherSideReps: 7,
            ),
          ],
        ),
      ],
    );
    final phone = _entry(
      id: "attempt-1",
      exercises: [
        const LoggedExercise(
          name: "Bench",
          sets: [LoggedSet(setNum: 1, completed: false)],
        ),
        const LoggedExercise(
          name: "Curl",
          sets: [
            LoggedSet(
              setNum: 1,
              completed: true,
              completedReps: 10,
              completedWeight: 40,
              setLoggedAt: "2026-12-30T12:03:00Z",
            ),
          ],
        ),
      ],
    );
    final saved = watchFinishEntry(phone: phone, existing: watch);
    expect(saved.id, "attempt-1");
    expect(saved.exercises.first.sets.first.completedReps, 8);
    expect(saved.exercises.first.sets.first.otherSideReps, 7);
    expect(saved.exercises.any((e) => e.name == "Curl"), isTrue);
  });

  test("a partial phone save does not replace a confirmed watch log", () {
    final watch = _entry(
      id: "attempt-1",
      exercises: [
        const LoggedExercise(
          name: "Bench",
          sets: [
            LoggedSet(setNum: 1, completed: true, completedReps: 8, completedWeight: 135),
            LoggedSet(setNum: 2, completed: true, completedReps: 8, completedWeight: 145),
          ],
        ),
      ],
    );
    final partial = _entry(
      id: "attempt-1",
      exercises: [
        const LoggedExercise(
          name: "Bench",
          sets: [
            LoggedSet(setNum: 1, completed: true, completedReps: 6, completedWeight: 95, setLoggedAt: "2026-12-30T11:00:00Z"),
          ],
        ),
      ],
    );
    final saved = watchFinishEntry(phone: partial, existing: watch);
    expect(saved.id, watch.id);
    expect(saved.exercises.single.sets.length, 2);
    expect(saved.exercises.single.sets[1].completedWeight, 145);
  });

  test("a later edit replaces a watch-finished log", () {
    final edited = _entry(
      id: "attempt-1",
      watchShared: false,
      exercises: [
        const LoggedExercise(
          name: "Bench",
          sets: [LoggedSet(setNum: 1, completed: true, completedReps: 5, completedWeight: 95)],
        ),
      ],
    );
    expect(shouldMergeWatchFinish(edited), isFalse);
    final saved = replaceSavedLog(edited);
    expect(saved.exercises.single.sets.single.completedReps, 5);
    expect(saved.exercises.single.sets.length, 1);
    expect(saved.watchShared, isFalse);
  });

  test("a finish-time save is the only append that merges", () {
    final finish = _entry(
      id: "attempt-1",
      exercises: [
        const LoggedExercise(
          name: "Bench",
          sets: [LoggedSet(setNum: 1, completed: false)],
        ),
      ],
    );
    expect(shouldMergeWatchFinish(finish), isTrue);
  });

  test("no existing watch log saves the phone entry unchanged", () {
    final phone = _entry(
      id: "attempt-1",
      watchShared: false,
      exercises: [
        const LoggedExercise(
          name: "Bench",
          sets: [LoggedSet(setNum: 1, completed: true, completedReps: 5, completedWeight: 100)],
        ),
      ],
    );
    final saved = watchFinishEntry(phone: phone, existing: null);
    expect(saved.id, "attempt-1");
    expect(saved.exercises.single.sets.single.completedReps, 5);
  });
}
