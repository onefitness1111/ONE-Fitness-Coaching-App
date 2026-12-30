import Foundation

/// SAMPLE DATA used by previews, tests, and screenshot runs. Never a live client.
public enum SampleData {
    public static let clientId = "sample-client"

    public static var pushDay: ProgramDay {
        ProgramDay(
            id: "day-push",
            title: "Push",
            exercises: [
                ExercisePrescription(
                    id: "rx-bench",
                    name: "Dumbbell Bench Press",
                    exerciseId: "lib-db-bench",
                    sets: 3,
                    reps: 10,
                    weight: "35",
                    rest: "90",
                    equipment: ["Dumbbell"]
                ),
                ExercisePrescription(
                    id: "rx-ohp",
                    name: "Overhead Press",
                    exerciseId: "lib-ohp",
                    sets: 3,
                    reps: 8,
                    weight: "65",
                    rest: "90",
                    laterality: "bilateral",
                    supersetId: "ss-1",
                    equipment: ["Barbell"]
                ),
                ExercisePrescription(
                    id: "rx-raise",
                    name: "Lateral Raise",
                    exerciseId: "lib-raise",
                    sets: 3,
                    reps: 12,
                    weight: "15",
                    rest: "60",
                    laterality: "unilateral",
                    supersetId: "ss-1",
                    equipment: ["Dumbbell"]
                ),
                ExercisePrescription(
                    id: "rx-pushup",
                    name: "Push-Up",
                    exerciseId: "lib-pushup",
                    sets: 2,
                    reps: 12,
                    rest: "45"
                ),
                ExercisePrescription(
                    id: "rx-plank",
                    name: "Plank",
                    exerciseId: "lib-plank",
                    sets: 2,
                    reps: 0,
                    time: "40s",
                    rest: "30"
                ),
                ExercisePrescription(
                    id: "rx-row-erg",
                    name: "Row Erg",
                    exerciseId: "lib-row",
                    sets: 1,
                    reps: 0,
                    time: "8:00",
                    distance: "1500 m",
                    rest: nil
                ),
                ExercisePrescription(
                    id: "rx-box",
                    name: "Jab Cross",
                    exerciseId: "lib-jab",
                    sets: 3,
                    reps: 0,
                    rest: "60",
                    rounds: 3,
                    boxingDrill: true
                ),
            ]
        )
    }

    public static var program: SavedProgram {
        SavedProgram(id: "prog-sample", name: "Foundation", programDays: [pushDay, pullDay])
    }

    public static var pullDay: ProgramDay {
        ProgramDay(
            id: "day-pull",
            title: "Pull",
            exercises: [
                ExercisePrescription(
                    id: "rx-row",
                    name: "Barbell Row",
                    exerciseId: "lib-bb-row",
                    sets: 3,
                    reps: 8,
                    weight: "95",
                    rest: "90",
                    equipment: ["Barbell"]
                ),
            ]
        )
    }

    public static var lastPush: WorkoutLogEntry {
        WorkoutLogEntry(
            id: "log-sample-1",
            date: "2026-12-28",
            programId: "prog-sample",
            programName: "Foundation",
            dayId: "day-push",
            dayTitle: "Push",
            exercises: [
                LoggedExercise(
                    name: "Dumbbell Bench Press",
                    exerciseId: "lib-db-bench",
                    sets: [
                        LoggedSet(setNum: 1, targetReps: 10, completedReps: 10, completedWeight: 35, completed: true),
                        LoggedSet(setNum: 2, targetReps: 10, completedReps: 10, completedWeight: 35, completed: true),
                        LoggedSet(setNum: 3, targetReps: 10, completedReps: 9, completedWeight: 35, completed: true),
                    ]
                ),
            ],
            loggedAt: "2026-12-28T18:00:00Z"
        )
    }

    public static func startedEngine() -> SessionEngine {
        let engine = SessionEngine()
        engine.start(
            program: program,
            day: pushDay,
            attempt: WorkoutAttempt(
                id: "attempt-sample",
                clientId: clientId,
                programId: program.id,
                dayId: pushDay.id
            ),
            history: [lastPush],
            clientId: clientId
        )
        return engine
    }
}
