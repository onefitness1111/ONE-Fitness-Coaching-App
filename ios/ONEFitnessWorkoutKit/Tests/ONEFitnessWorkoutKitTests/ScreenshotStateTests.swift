import XCTest
@testable import ONEFitnessWorkoutKit

final class ScreenshotStateTests: XCTestCase {
    func testSupersetCrownLabelFitsAWatchEdge() {
        let engine = SessionEngine()
        let day = ProgramDay(
            id: "push",
            title: "Push",
            exercises: [
                ExercisePrescription(id: "a", name: "Mid cable fly", sets: 3, reps: 12, supersetId: "ss"),
                ExercisePrescription(id: "b", name: "Dumbbell lateral raise", sets: 3, reps: 12, supersetId: "ss"),
            ]
        )
        engine.start(
            program: SavedProgram(id: "p", name: "Strength", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "a1", clientId: "c", programId: "p", dayId: "push"),
            history: [],
            clientId: "c"
        )
        XCTAssertEqual(engine.superSetCrownLabel, "SET A")
        XCTAssertFalse(engine.superSetCrownLabel?.contains("\n") ?? true)
        XCTAssertLessThanOrEqual(engine.superSetCrownLabel?.count ?? 99, 6)
    }

    func testUnilateralSideLabels() {
        let engine = SessionEngine()
        let day = ProgramDay(
            id: "push-b",
            title: "Push B",
            exercises: [
                ExercisePrescription(id: "lat", name: "Cable lateral raise", sets: 3, reps: 12, laterality: "unilateral"),
            ]
        )
        engine.start(
            program: SavedProgram(id: "p", name: "Strength", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "a1", clientId: "c", programId: "p", dayId: "push-b"),
            history: [],
            clientId: "c"
        )
        XCTAssertEqual(engine.sideLabel(), "First Side")
        engine.editReps(12)
        engine.editWeightLbs(20)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.sideLabel(), "Other Side")
        XCTAssertFalse(engine.restRunning)
    }

    func testSummaryDurationUsesElapsedSeconds() {
        let engine = SampleData.startedEngine()
        engine.tick(seconds: 756)
        let stats = engine.summary(heartRate: 132, calories: 94)
        XCTAssertEqual(stats.durationSeconds, 756)
        XCTAssertEqual(WorkoutRules.formatRestClock(stats.durationSeconds), "12:36")
    }

    func testBoxingClockFormatsRoundAndBreak() {
        XCTAssertEqual(WorkoutRules.formatRestClock(150), "2:30")
        XCTAssertEqual(WorkoutRules.formatRestClock(90), "1:30")
        let drill = ExercisePrescription(
            id: "box",
            name: "Single Arm",
            sets: 3,
            reps: 0,
            rounds: 1,
            boxingDrill: true
        )
        XCTAssertEqual(WorkoutRules.logKind(drill), .boxing)
    }

    func testRestStartsAfterANonFinalSet() {
        let engine = SampleData.startedEngine()
        engine.editReps(8)
        engine.editWeightLbs(155)
        XCTAssertTrue(engine.logSet())
        XCTAssertTrue(engine.restRunning)
        XCTAssertGreaterThan(engine.restRemaining ?? 0, 0)
        engine.tick(seconds: 12)
        XCTAssertTrue(engine.restRunning)
        XCTAssertGreaterThan(engine.restRemaining ?? 0, 0)
    }
}
