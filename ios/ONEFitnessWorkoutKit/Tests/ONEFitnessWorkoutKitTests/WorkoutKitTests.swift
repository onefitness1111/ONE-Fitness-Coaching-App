import XCTest
@testable import ONEFitnessWorkoutKit

final class WorkoutKitTests: XCTestCase {
    func testPlaceholdersAreNotLoggedUntilConfirm() {
        let engine = SampleData.startedEngine()
        XCTAssertEqual(engine.currentExercise?.name, "Dumbbell Bench Press")
        XCTAssertEqual(engine.placeholderReps(), 10)
        XCTAssertEqual(engine.placeholderWeightLbs(), 35)
        XCTAssertFalse(engine.logSet())
        XCTAssertNil(engine.logged["rx-bench"]?[1])
    }

    func testLogSetAdvancesAndStartsRestExceptFinalSet() {
        let engine = SampleData.startedEngine()
        engine.editReps(10)
        engine.editWeightLbs(35)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.setNum, 2)
        XCTAssertEqual(engine.restRemaining, 90)
        XCTAssertTrue(engine.restRunning)

        engine.editReps(10)
        engine.editWeightLbs(35)
        XCTAssertTrue(engine.logSet())
        engine.editReps(9)
        engine.editWeightLbs(35)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.currentExercise?.name, "Overhead Press")
        XCTAssertFalse(engine.restRunning)
    }

    func testSwipeDoesNotCompleteExercise() {
        let engine = SampleData.startedEngine()
        engine.swipeBy(1)
        XCTAssertEqual(engine.currentExercise?.name, "Overhead Press")
        XCTAssertNil(engine.logged["rx-bench"]?[1])
        XCTAssertEqual(engine.exerciseIndex, 1)
    }

    func testLongPressRecallSetOneAndLaterSets() {
        let engine = SampleData.startedEngine()
        XCTAssertTrue(engine.recall(field: "reps"))
        XCTAssertEqual(engine.currentDraft().reps, 10)
        XCTAssertTrue(engine.recall(field: "weight"))
        XCTAssertEqual(engine.currentDraft().weightLbs, 35)
        XCTAssertTrue(engine.logSet())
        engine.editReps(nil)
        engine.editWeightLbs(nil)
        XCTAssertTrue(engine.recall(field: "reps"))
        XCTAssertEqual(engine.currentDraft().reps, 10)
    }

    func testRecallWithoutHistoryLeavesFieldUnfilled() {
        let engine = SessionEngine()
        engine.start(
            program: SampleData.program,
            day: SampleData.pushDay,
            attempt: WorkoutAttempt(id: "a", clientId: "c", programId: "p", dayId: "d"),
            history: [],
            clientId: "c"
        )
        XCTAssertFalse(engine.recall(field: "reps"))
        XCTAssertNil(engine.currentDraft().reps)
    }

    func testSupersetAdvancesWithoutRestThenRestsAfterB() {
        let engine = SampleData.startedEngine()
        // Finish bench so the next unfinished exercise is the superset.
        for _ in 1...3 {
            engine.editReps(10)
            engine.editWeightLbs(35)
            XCTAssertTrue(engine.logSet())
        }
        XCTAssertEqual(engine.supersetLabel, "SUPERSET · A of B")
        engine.editReps(8)
        engine.editWeightLbs(65)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.currentExercise?.name, "Lateral Raise")
        XCTAssertFalse(engine.restRunning)
        XCTAssertEqual(engine.sideLabel(), "First Side")
    }

    func testUnilateralRequiresBothSides() {
        let engine = SampleData.startedEngine()
        engine.swipeToExercise(2)
        XCTAssertEqual(engine.sideLabel(), "First Side")
        engine.editReps(12)
        engine.editWeightLbs(15)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.sideLabel(), "Other Side")
        XCTAssertEqual(engine.logged["rx-raise"]?[1]?.completed, false)
        engine.editReps(12)
        engine.editWeightLbs(15)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.logged["rx-raise"]?[1]?.completed, true)
    }

    func testUndoRestoresPreviousSet() {
        let engine = SampleData.startedEngine()
        engine.editReps(10)
        engine.editWeightLbs(35)
        XCTAssertTrue(engine.logSet())
        engine.undoLastSet()
        XCTAssertNil(engine.logged["rx-bench"]?[1]?.completedReps)
        XCTAssertEqual(engine.logged["rx-bench"]?[1]?.clearedFields.contains("completedReps"), true)
        XCTAssertEqual(engine.setNum, 1)
    }

    func testCanonicalWeightDisplayIgnoresLoggingPrefs() {
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 35), "35")
        XCTAssertEqual(WorkoutRules.displayUnitLabel(), "lbs")
        var prefs = WeightLoggingPrefs(unit: .kg, barbell: .addedToBar, dumbbell: .perDumbbell, ezBarWeightLb: 20)
        let entered = WorkoutRules.canonicalLbsToEntered(totalLbs: 65, prefs: prefs, kind: .barbell)
        let canonical = WorkoutRules.enteredToCanonicalLbs(entered: entered, prefs: prefs, kind: .barbell)
        XCTAssertEqual(canonical, 65, accuracy: 0.05)
        prefs.unit = .lbs
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 65), "65")
    }

    func testEzBarDefaultIsTwentyPounds() {
        let prefs = WeightLoggingPrefs()
        XCTAssertEqual(prefs.ezBarWeightLb, 20)
        let total = WorkoutRules.enteredToCanonicalLbs(
            entered: 30,
            prefs: WeightLoggingPrefs(barbell: .addedToBar, ezBarWeightLb: 20),
            kind: .ezBar
        )
        XCTAssertEqual(total, 50)
    }

    func testNewestTimestampWinsWithoutSilentOverwrite() {
        let older = LiveFieldStamp(value: 10, at: Date(timeIntervalSince1970: 10))
        let newer = LiveFieldStamp(value: 12, at: Date(timeIntervalSince1970: 20))
        let merged = WorkoutRules.mergeLiveField(older, newer)
        XCTAssertEqual(merged.value, 12)
        let kept = WorkoutRules.mergeLiveField(newer, older)
        XCTAssertEqual(kept.value, 12)
    }

    func testOutboxDedupesSameSetField() {
        let first = OutboxOp(clientId: "c", date: "2026-12-30", dayId: "d", programId: "p", exerciseId: "e", setNum: 1, field: "reps", value: 8, at: Date(), attemptId: "a")
        var second = first
        second.value = 10
        let queued = WorkoutRules.queueLiveLogOp(WorkoutRules.queueLiveLogOp([], first), second)
        XCTAssertEqual(queued.count, 1)
        XCTAssertEqual(queued[0].value, 10)
    }

    func testHealthKitWriteIsOncePerAttempt() {
        let engine = SampleData.startedEngine()
        XCTAssertTrue(engine.shouldWriteHealthKit(attemptId: "attempt-sample"))
        XCTAssertFalse(engine.shouldWriteHealthKit(attemptId: "attempt-sample"))
    }

    func testFinishEarlyMarksIncomplete() {
        let engine = SampleData.startedEngine()
        engine.editReps(10)
        engine.editWeightLbs(35)
        XCTAssertTrue(engine.logSet())
        engine.requestFinish()
        let entry = engine.finish(early: true, heartRate: 128, calories: 90)
        XCTAssertEqual(entry?.incomplete, true)
        XCTAssertEqual(engine.phase, .summary)
    }

    func testRestoreAfterRestartKeepsAttemptAndSets() throws {
        let engine = SampleData.startedEngine()
        engine.editReps(10)
        engine.editWeightLbs(35)
        XCTAssertTrue(engine.logSet())
        let data = try JSONEncoder().encode(engine.snapshot())
        let snap = try JSONDecoder().decode(SessionSnapshot.self, from: data)
        let restored = SessionEngine()
        restored.restore(snap)
        XCTAssertEqual(restored.attempt?.id, "attempt-sample")
        XCTAssertEqual(restored.logged["rx-bench"]?[1]?.completedReps, 10)
        XCTAssertEqual(restored.setNum, 2)
    }

    func testRestParserAndKinds() {
        XCTAssertEqual(WorkoutRules.parseRestSeconds("90"), 90)
        XCTAssertEqual(WorkoutRules.parseRestSeconds("1:30"), 90)
        XCTAssertEqual(WorkoutRules.parseRestSeconds("2m"), 120)
        XCTAssertEqual(WorkoutRules.logKind(SampleData.pushDay.exercises[0]), .strength)
        XCTAssertEqual(WorkoutRules.logKind(SampleData.pushDay.exercises[3]), .bodyweight)
        XCTAssertEqual(WorkoutRules.logKind(SampleData.pushDay.exercises[4]), .timed)
        // Phone rule: a prescribed time wins over distance, matching set_completion.dart.
        XCTAssertEqual(WorkoutRules.logKind(SampleData.pushDay.exercises[5]), .timed)
        XCTAssertEqual(WorkoutRules.logKind(SampleData.pushDay.exercises[6]), .boxing)
    }

    func testWeightedLiftWithBlankPrescriptionStillShowsWeight() {
        let bench = ExercisePrescription(
            id: "rx-real-bench",
            name: "Barbell flat bench press",
            sets: 4,
            reps: 8,
            weight: "",
            equipment: ["Barbell", "Bench"]
        )
        XCTAssertEqual(WorkoutRules.logKind(bench), .strength)
        XCTAssertTrue(WorkoutRules.isWeightedMovement(bench))
        let unnamed = ExercisePrescription(
            id: "rx-name-only",
            name: "Barbell flat bench press",
            sets: 4,
            reps: 8,
            weight: nil
        )
        XCTAssertEqual(WorkoutRules.logKind(unnamed), .strength)
        let pushUp = ExercisePrescription(id: "rx-push", name: "Push-Up", sets: 2, reps: 12)
        XCTAssertEqual(WorkoutRules.logKind(pushUp), .bodyweight)
    }

    func testBoxingDayClockReadsPhoneSettings() {
        let clock = BoxingDayClock.parse([
            "totalRounds": 15,
            "roundSeconds": 150,
            "breakSeconds": 90,
        ])
        XCTAssertEqual(clock?.totalRounds, 15)
        XCTAssertEqual(clock?.roundSeconds, 150)
        XCTAssertEqual(clock?.breakSeconds, 90)
        XCTAssertNil(BoxingDayClock.parse(["totalRounds": 15]))
    }
}
