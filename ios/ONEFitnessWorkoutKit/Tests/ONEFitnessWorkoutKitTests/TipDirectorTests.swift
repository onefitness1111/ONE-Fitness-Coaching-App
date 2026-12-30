import XCTest
@testable import ONEFitnessWorkoutKit

final class TipDirectorTests: XCTestCase {
    func testTipShowsOnceThenStaysDismissed() {
        let director = TipDirector()
        let home = TipMoment(screen: "home")
        director.consider(home)
        XCTAssertEqual(director.current, .homeStart)
        director.dismissCurrent()
        director.consider(home)
        XCTAssertNil(director.current)
        XCTAssertTrue(director.dismissed.contains(.homeStart))
    }

    func testSecondaryTipDefersWithoutStacking() {
        let director = TipDirector()
        let moment = TipMoment(
            screen: "exercise",
            editingField: "reps",
            draftLooksValid: true
        )
        director.consider(moment)
        XCTAssertEqual(director.current, .crownReps)
        XCTAssertFalse(director.deferred.isEmpty)
        let first = director.current
        director.consider(moment)
        XCTAssertEqual(director.current, first)
        director.dismissCurrent()
        director.presentDeferred(moment)
        XCTAssertNotNil(director.current)
        XCTAssertNotEqual(director.current, first)
    }

    func testOptionalTipsOnlyWhenWorkoutUsesTheFeature() {
        let strength = TipMoment(screen: "exercise", logKind: .strength)
        XCTAssertFalse(TipDirector.triggers(for: strength).contains(.boxing))
        XCTAssertFalse(TipDirector.triggers(for: strength).contains(.timed))
        XCTAssertFalse(TipDirector.triggers(for: strength).contains(.unilateral))
        XCTAssertFalse(TipDirector.triggers(for: strength).contains(.supersetCrown))

        let boxing = TipMoment(screen: "exercise", logKind: .boxing)
        XCTAssertTrue(TipDirector.triggers(for: boxing).contains(.boxing))
        let timed = TipMoment(screen: "exercise", logKind: .timed)
        XCTAssertTrue(TipDirector.triggers(for: timed).contains(.timed))
        let uni = TipMoment(screen: "exercise", isUnilateral: true, logKind: .strength)
        XCTAssertTrue(TipDirector.triggers(for: uni).contains(.unilateral))
        let ss = TipMoment(screen: "exercise", isSuperset: true, logKind: .strength)
        XCTAssertTrue(TipDirector.triggers(for: ss).contains(.supersetCrown))
    }

    func testRecallTipsOnlyWhenAValueExists() {
        let noHistory = TipMoment(screen: "exercise", setNum: 1, hasHistoryRecall: false)
        XCTAssertFalse(TipDirector.triggers(for: noHistory).contains(.holdHistory))
        let history = TipMoment(screen: "exercise", setNum: 1, hasHistoryRecall: true)
        XCTAssertTrue(TipDirector.triggers(for: history).contains(.holdHistory))
        let laterEmpty = TipMoment(screen: "exercise", setNum: 2, hasPreviousSetRecall: false)
        XCTAssertFalse(TipDirector.triggers(for: laterEmpty).contains(.holdPrevious))
        let later = TipMoment(screen: "exercise", setNum: 2, hasPreviousSetRecall: true)
        XCTAssertTrue(TipDirector.triggers(for: later).contains(.holdPrevious))
    }

    func testTipsNeverTouchTimersOrInputs() {
        let director = TipDirector()
        XCTAssertFalse(director.mayTouchTimers)
        XCTAssertFalse(director.mayEditInputs)
        XCTAssertFalse(director.mayLogSets)
        let engine = SampleData.startedEngine()
        engine.editReps(10)
        engine.editWeightLbs(35)
        XCTAssertTrue(engine.logSet())
        let restBefore = engine.restRemaining
        director.consider(TipMoment(screen: "exercise", restRunning: true, timedExerciseRunning: true))
        XCTAssertNil(director.current)
        XCTAssertEqual(engine.restRemaining, restBefore)
        XCTAssertEqual(engine.currentDraft().reps, nil)
    }

    func testSyncedTipOnlyAfterBackendConfirm() {
        let pending = TipMoment(
            screen: "summary",
            justFinishedWorkout: true,
            syncStatus: .pendingSync
        )
        let pendingTips = TipDirector.triggers(for: pending)
        XCTAssertTrue(pendingTips.contains(.summary))
        XCTAssertTrue(pendingTips.contains(.offline))
        XCTAssertFalse(pendingTips.contains(.synced))

        let local = TipMoment(
            screen: "summary",
            justFinishedWorkout: true,
            offline: true,
            syncStatus: .savedLocally
        )
        XCTAssertFalse(TipDirector.triggers(for: local).contains(.synced))

        let synced = TipMoment(
            screen: "summary",
            justFinishedWorkout: true,
            syncStatus: .synced
        )
        XCTAssertTrue(TipDirector.triggers(for: synced).contains(.synced))
        XCTAssertFalse(TipDirector.triggers(for: synced).contains(.offline))
    }

    func testSkipAllAndReplayAndReset() {
        let director = TipDirector()
        director.consider(TipMoment(screen: "home"))
        director.skipAllTips()
        director.consider(TipMoment(screen: "home"))
        XCTAssertNil(director.current)
        director.replay(.swipeExercises)
        XCTAssertEqual(director.current, .swipeExercises)
        director.dismissCurrent()
        XCTAssertNil(director.current)
        director.resetAll()
        director.consider(TipMoment(screen: "home"))
        XCTAssertEqual(director.current, .homeStart)
    }

    func testResumeTipOnlyWhenWorkoutIsActive() {
        XCTAssertFalse(TipDirector.triggers(for: TipMoment(screen: "home")).contains(.resume))
        XCTAssertTrue(TipDirector.triggers(for: TipMoment(screen: "home", hasActiveWorkout: true)).contains(.resume))
    }
}
