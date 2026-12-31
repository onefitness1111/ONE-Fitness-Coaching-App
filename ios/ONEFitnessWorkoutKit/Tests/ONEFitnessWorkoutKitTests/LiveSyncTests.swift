import XCTest
@testable import ONEFitnessWorkoutKit

final class LiveSyncTests: XCTestCase {
    func testRemoteSetMovesWatchToFirstUnfinishedExercise() {
        let engine = SampleData.startedEngine()
        let later = Date()
        engine.applyRemote(exerciseId: "rx-bench", setNum: 1, field: "reps", value: 10, at: later)
        engine.applyRemote(exerciseId: "rx-bench", setNum: 1, field: "weight", value: 35, at: later)
        engine.applyRemote(exerciseId: "rx-bench", setNum: 2, field: "reps", value: 10, at: later)
        engine.applyRemote(exerciseId: "rx-bench", setNum: 2, field: "weight", value: 35, at: later)
        engine.applyRemote(exerciseId: "rx-bench", setNum: 3, field: "reps", value: 9, at: later)
        engine.applyRemote(exerciseId: "rx-bench", setNum: 3, field: "weight", value: 35, at: later)
        engine.jumpToFirstUnfinished()
        XCTAssertEqual(engine.currentExercise?.id, "rx-ohp")
        XCTAssertEqual(engine.setNum, 1)
    }

    func testOlderRemoteValueDoesNotReplaceNewerSet() {
        let engine = SampleData.startedEngine()
        let newer = Date()
        let older = newer.addingTimeInterval(-30)
        engine.applyRemote(exerciseId: "rx-bench", setNum: 1, field: "reps", value: 8, at: newer)
        engine.applyRemote(exerciseId: "rx-bench", setNum: 1, field: "reps", value: 4, at: older)
        XCTAssertEqual(engine.logged["rx-bench"]?[1]?.completedReps, 8)
    }

    func testUndoQueuesAClearForTheOtherDevice() {
        let engine = SampleData.startedEngine()
        engine.editReps(10)
        engine.editWeightLbs(35)
        XCTAssertTrue(engine.logSet())
        engine.undoLastSet()
        XCTAssertNil(engine.logged["rx-bench"]?[1]?.completedReps)
        XCTAssertTrue(engine.pendingOps.contains { $0.exerciseId == "rx-bench" && $0.setNum == 1 && $0.field == "reps" && $0.value == nil })
        XCTAssertEqual(engine.pendingOps.filter { $0.exerciseId == "rx-bench" && $0.setNum == 1 }.count, 4)
        XCTAssertEqual(engine.syncStatus, .pendingSync)
    }

    func testSameAttemptDoesNotCreateASecondLogId() {
        let engine = SampleData.startedEngine()
        engine.editReps(10)
        engine.editWeightLbs(35)
        XCTAssertTrue(engine.logSet())
        let entry = engine.finish(early: true, heartRate: nil, calories: nil)
        XCTAssertEqual(entry?.id, engine.attempt?.id)
    }
}
