import XCTest
@testable import ONEFitnessWorkoutKit

final class HistoryMatchTests: XCTestCase {
    func testDayScopedLookupUsesExactNameAndSameDay() {
        let logs = [
            log(id: "old", dayId: "push-old", name: "Barbell flat bench press", set: 1, reps: nil, weight: 155, loggedAt: "2026-11-06T12:00:00Z"),
            log(id: "same", dayId: "push-now", name: "Barbell flat bench press", set: 1, reps: 8, weight: 135, loggedAt: "2026-12-20T12:00:00Z"),
        ]
        let hit = WorkoutRules.lastSetOnDay(
            logs: logs,
            exerciseName: "Barbell flat bench press",
            setNum: 1,
            dayId: "push-now"
        )
        XCTAssertEqual(hit?.weight, 135)
        XCTAssertEqual(hit?.reps, 8)
        XCTAssertNil(
            WorkoutRules.lastSetOnDay(
                logs: logs,
                exerciseName: "barbell flat bench press",
                setNum: 1,
                dayId: "push-now"
            )
        )
        XCTAssertNil(
            WorkoutRules.lastSetOnDay(
                logs: logs,
                exerciseName: "Barbell flat bench press",
                setNum: 1,
                dayId: "pull-now"
            )
        )
    }

    func testNewProgramDayCarriesExactNameHistory() {
        let exercise = ExercisePrescription(
            id: "znq9dpyk",
            name: "Barbell flat bench press",
            exerciseId: "ex-barbell-flat-bench-press",
            sets: 4,
            reps: 8,
            equipment: ["Barbell"]
        )
        let logs = [
            log(
                id: "earlier",
                dayId: "sg2pssqe",
                programId: "h5dbrfwj",
                name: "Barbell flat bench press",
                set: 1,
                reps: 8,
                weight: 135,
                loggedAt: "2026-11-06T12:41:00Z"
            ),
            log(
                id: "later",
                dayId: "sg2pssqe",
                programId: "h5dbrfwj",
                name: "Barbell flat bench press",
                set: 1,
                reps: nil,
                weight: 155,
                loggedAt: "2026-11-06T12:43:00Z"
            ),
        ]
        let hit = WorkoutRules.previousPerformance(
            logs: logs,
            exercise: exercise,
            setNum: 1,
            dayId: "8fdkpbbe"
        )
        XCTAssertEqual(hit?.weight, 155)
        XCTAssertEqual(hit?.reps, 8)
    }

    func testNewProgramDayCarriesRowFromPreviousProgram() {
        let exercise = ExercisePrescription(
            id: "row-now",
            name: "Barbell bent-over row",
            exerciseId: "ex-barbell-bent-over-row",
            sets: 4,
            reps: 8,
            equipment: ["Barbell"]
        )
        let logs = [
            log(
                id: "prev-pull",
                dayId: "6b01ctlo",
                programId: "h5dbrfwj",
                name: "Barbell bent-over row",
                set: 1,
                reps: 8,
                weight: 450,
                loggedAt: "2026-11-17T12:44:00Z"
            ),
        ]
        let hit = WorkoutRules.previousPerformance(
            logs: logs,
            exercise: exercise,
            setNum: 1,
            dayId: "taxmxaw4"
        )
        XCTAssertEqual(hit?.reps, 8)
        XCTAssertEqual(hit?.weight, 450)
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 450), "450")
        XCTAssertEqual(WorkoutRules.displayUnitLabel(), "lbs")
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 450, unit: .kg), "204.1")
    }

    func testLibraryIdCarriesARenamedExercise() {
        let exercise = ExercisePrescription(
            id: "row-now",
            name: "Barbell bent-over row",
            exerciseId: "ex-barbell-bent-over-row",
            sets: 4,
            reps: 8,
            equipment: ["Barbell"]
        )
        let logs = [
            WorkoutLogEntry(
                id: "prev-pull",
                date: "2026-11-17",
                programId: "older-program",
                programName: "Previous",
                dayId: "old-pull",
                dayTitle: "Pull",
                exercises: [
                    LoggedExercise(
                        name: "Bent over row",
                        exerciseId: "ex-barbell-bent-over-row",
                        sets: [LoggedSet(setNum: 1, completedReps: 8, completedWeight: 450, completed: true)]
                    ),
                ],
                loggedAt: "2026-11-17T12:44:00Z"
            ),
        ]
        let hit = WorkoutRules.previousPerformance(
            logs: logs,
            exercise: exercise,
            setNum: 1,
            dayId: "taxmxaw4"
        )
        XCTAssertEqual(hit?.reps, 8)
        XCTAssertEqual(hit?.weight, 450)
    }

    func testSameDayStillWinsOverOlderProgram() {
        let exercise = ExercisePrescription(
            id: "bench-now",
            name: "Barbell flat bench press",
            exerciseId: "ex-barbell-flat-bench-press",
            sets: 4,
            reps: 8,
            equipment: ["Barbell"]
        )
        let logs = [
            log(id: "old", dayId: "push-old", name: "Barbell flat bench press", set: 1, reps: 8, weight: 155, loggedAt: "2026-11-06T12:00:00Z"),
            log(id: "now", dayId: "push-now", name: "Barbell flat bench press", set: 1, reps: 6, weight: 135, loggedAt: "2026-12-20T12:00:00Z"),
        ]
        let hit = WorkoutRules.previousPerformance(
            logs: logs,
            exercise: exercise,
            setNum: 1,
            dayId: "push-now"
        )
        XCTAssertEqual(hit?.weight, 135)
        XCTAssertEqual(hit?.reps, 6)
    }

    func testSwappedInRowUsesLibraryIdAcrossPrograms() {
        var exercise = ExercisePrescription(
            id: "new-row",
            name: "Barbell bent-over row",
            exerciseId: "ex-barbell-bent-over-row",
            sets: 4,
            reps: 8,
            equipment: ["Barbell"]
        )
        exercise.swappedIn = true
        let logs = [
            WorkoutLogEntry(
                id: "prev-pull",
                date: "2026-11-17",
                programId: "older-program",
                programName: "Previous",
                dayId: "old-pull",
                dayTitle: "Pull",
                exercises: [
                    LoggedExercise(
                        name: "Bent over row",
                        exerciseId: "ex-barbell-bent-over-row",
                        sets: [LoggedSet(setNum: 1, completedReps: 8, completedWeight: 450, completed: true)]
                    ),
                ]
            ),
        ]
        let hit = WorkoutRules.previousPerformance(
            logs: logs,
            exercise: exercise,
            setNum: 1,
            dayId: "taxmxaw4"
        )
        XCTAssertEqual(hit?.reps, 8)
        XCTAssertEqual(hit?.weight, 450)
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 450), "450")
        XCTAssertEqual(WorkoutRules.displayUnitLabel(), "lbs")
    }

    func testClockUnderOneMinuteCountsAsCompletedTime() {
        XCTAssertTrue(WorkoutRules.hasPositiveMeasure("0:30"))
        XCTAssertFalse(WorkoutRules.hasPositiveMeasure("0:00"))
    }

    func testExtraSetUsesClosestEarlierCompletedWeight() {
        let exercise = ExercisePrescription(id: "rx", name: "Bench", sets: 4, reps: 8)
        let logs = [
            WorkoutLogEntry(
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
                            LoggedSet(setNum: 3, completedReps: 6, completedWeight: 155, completed: true),
                        ]
                    ),
                ],
                loggedAt: "2026-11-06T12:00:00Z"
            ),
        ]
        let hit = WorkoutRules.previousPerformance(logs: logs, exercise: exercise, setNum: 4, dayId: "push")
        XCTAssertEqual(hit?.weight, 155)
        XCTAssertEqual(hit?.reps, 6)
    }

    func testCanonicalPoundsDisplayIgnoresUnitToggle() {
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 450), "450")
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 155), "155")
        let kgPrefs = WeightLoggingPrefs(unit: .kg)
        let entered = WorkoutRules.canonicalLbsToEntered(totalLbs: 450, prefs: kgPrefs, kind: .barbell)
        XCTAssertEqual(
            WorkoutRules.enteredToCanonicalLbs(entered: entered, prefs: kgPrefs, kind: .barbell),
            450,
            accuracy: 0.05
        )
        XCTAssertEqual(WorkoutRules.displayUnitLabel(), "lbs")
    }

    func testWatchSavedLogKeepsCanonicalWeightForPhoneHistory() {
        let engine = SessionEngine()
        let day = ProgramDay(
            id: "push-now",
            title: "Push",
            exercises: [
                ExercisePrescription(
                    id: "rx-bench",
                    name: "Barbell flat bench press",
                    exerciseId: "ex-barbell-flat-bench-press",
                    sets: 1,
                    reps: 8,
                    equipment: ["Barbell"]
                ),
            ]
        )
        let program = SavedProgram(id: "prog", name: "Strength", programDays: [day])
        engine.start(
            program: program,
            day: day,
            attempt: WorkoutAttempt(id: "attempt-watch", clientId: "c", programId: "prog", dayId: "push-now"),
            history: [],
            clientId: "c"
        )
        engine.editReps(8)
        engine.editWeightLbs(450)
        XCTAssertTrue(engine.logSet())
        let entry = engine.finish(early: false, heartRate: nil, calories: nil)
        XCTAssertEqual(entry?.exercises.first?.sets.first?.completedWeight, 450)
        XCTAssertEqual(entry?.exercises.first?.sets.first?.completedReps, 8)
        XCTAssertEqual(entry?.exercises.first?.name, "Barbell flat bench press")
        XCTAssertEqual(entry?.dayId, "push-now")
        let phoneWouldRead = WorkoutRules.lastSetOnDay(
            logs: [entry!],
            exerciseName: "Barbell flat bench press",
            setNum: 1,
            dayId: "push-now"
        )
        XCTAssertEqual(phoneWouldRead?.weight, 450)
        XCTAssertEqual(phoneWouldRead?.reps, 8)
    }

    private func log(
        id: String,
        dayId: String,
        programId: String = "prog",
        name: String,
        set: Int,
        reps: Int?,
        weight: Double,
        loggedAt: String = "2026-11-06T12:00:00Z"
    ) -> WorkoutLogEntry {
        WorkoutLogEntry(
            id: id,
            date: "2026-11-06",
            programId: programId,
            programName: "Program",
            dayId: dayId,
            dayTitle: "Day",
            exercises: [
                LoggedExercise(
                    name: name,
                    sets: [LoggedSet(setNum: set, completedReps: reps, completedWeight: weight, completed: true)]
                ),
            ],
            loggedAt: loggedAt
        )
    }
}
