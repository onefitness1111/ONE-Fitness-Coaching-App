import Foundation
@testable import ONEFitnessWorkoutKit

/// Shared phone and watch recall cases. Dart tests use the same stories.
public enum CarryOverVectors {
    public struct Case: Sendable {
        public var name: String
        public var exercise: ExercisePrescription
        public var setNum: Int
        public var dayId: String
        public var logs: [WorkoutLogEntry]
        public var reps: Int?
        public var weight: Double?
    }

    public static let extraSetPrefersExactThenClosest: Case = {
        let exercise = ExercisePrescription(id: "rx", name: "Bench", sets: 4, reps: 8)
        let olderExact = WorkoutLogEntry(
            id: "older",
            date: "2026-11-01",
            programId: "prog",
            programName: "Program",
            dayId: "push",
            dayTitle: "Push",
            exercises: [
                LoggedExercise(
                    name: "Bench",
                    sets: [LoggedSet(setNum: 4, completedReps: 5, completedWeight: 185, completed: true)]
                ),
            ],
            loggedAt: "2026-11-01T12:00:00Z"
        )
        let newerWithoutFour = WorkoutLogEntry(
            id: "newer",
            date: "2026-11-06",
            programId: "prog",
            programName: "Program",
            dayId: "push",
            dayTitle: "Push",
            exercises: [
                LoggedExercise(
                    name: "Bench",
                    sets: [
                        LoggedSet(setNum: 1, completedReps: 8, completedWeight: 135, completed: true),
                        LoggedSet(setNum: 2, completedReps: 8, completedWeight: 145, completed: true),
                        LoggedSet(setNum: 3, completedReps: 6, completedWeight: 155, completed: true),
                    ]
                ),
            ],
            loggedAt: "2026-11-06T12:00:00Z"
        )
        return Case(
            name: "exact set 4 wins over a newer earlier set",
            exercise: exercise,
            setNum: 4,
            dayId: "push",
            logs: [olderExact, newerWithoutFour],
            reps: 5,
            weight: 185
        )
    }()

    public static let newProgramAddsSet: Case = {
        let exercise = ExercisePrescription(id: "rx", name: "Bench", sets: 4, reps: 8)
        let prior = WorkoutLogEntry(
            id: "prior",
            date: "2026-11-06",
            programId: "prog",
            programName: "Program",
            dayId: "push",
            dayTitle: "Push",
            exercises: [
                LoggedExercise(
                    name: "Bench",
                    sets: [
                        LoggedSet(setNum: 1, completedReps: 8, completedWeight: 135, completed: true),
                        LoggedSet(setNum: 2, completedReps: 8, completedWeight: 145, completed: true),
                        LoggedSet(setNum: 3, completedReps: 6, completedWeight: 155, completed: true),
                    ]
                ),
            ],
            loggedAt: "2026-11-06T12:00:00Z"
        )
        return Case(
            name: "a new extra set uses the closest earlier completed set",
            exercise: exercise,
            setNum: 4,
            dayId: "push",
            logs: [prior],
            reps: 6,
            weight: 155
        )
    }()
}
