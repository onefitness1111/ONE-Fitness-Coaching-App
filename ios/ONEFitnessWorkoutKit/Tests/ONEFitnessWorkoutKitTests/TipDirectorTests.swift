import XCTest
@testable import ONEFitnessWorkoutKit

final class TipDirectorTests: XCTestCase {
    func testOnlyGestureTutorialsAreFullScreen() {
        XCTAssertTrue(WatchTip.swipeExercises.isFullScreen)
        XCTAssertTrue(WatchTip.metricsSwipe.isFullScreen)
        XCTAssertTrue(WatchTip.crownAdjust.isFullScreen)
        XCTAssertTrue(WatchTip.crownAdjust.usesCrownDemo)
        XCTAssertTrue(WatchTip.supersetCrown.usesCrownDemo)
        XCTAssertFalse(WatchTip.swipeExercises.usesCrownDemo)
        XCTAssertFalse(WatchTip.cardioDistance.usesCrownDemo)
        XCTAssertTrue(WatchTip.holdRecall.isFullScreen)
        XCTAssertTrue(WatchTip.supersetCrown.isFullScreen)
        XCTAssertFalse(WatchTip.logSet.isFullScreen)
        XCTAssertFalse(WatchTip.homeStart.isFullScreen)
        XCTAssertFalse(WatchTip.skipRest.isFullScreen)
        XCTAssertFalse(WatchTip.pause.isFullScreen)
        XCTAssertFalse(WatchTip.synced.isFullScreen)
    }

    func testHomeStartIsAHintAndShowsOnce() {
        let director = TipDirector()
        director.consider(TipMoment(screen: "home"))
        XCTAssertNil(director.current)
        XCTAssertEqual(director.hint, .homeStart)
        director.dismissHint()
        director.consider(TipMoment(screen: "home"))
        XCTAssertNil(director.hint)
    }

    func testCrownDemoIsOneCombinedTutorial() {
        let tips = TipDirector.triggers(for: TipMoment(screen: "exercise", editingField: "reps"))
        XCTAssertTrue(tips.contains(.crownAdjust))
        XCTAssertFalse(tips.contains(.crownReps))
        XCTAssertFalse(tips.contains(.crownWeight))
        let weight = TipDirector.triggers(for: TipMoment(screen: "exercise", editingField: "weight"))
        XCTAssertTrue(weight.contains(.crownAdjust))
    }

    func testFullScreenTilesDoNotShowBackToBack() {
        let director = TipDirector()
        let moment = TipMoment(screen: "exercise", logKind: .strength)
        director.consider(moment)
        XCTAssertEqual(director.current, .swipeExercises)
        director.dismissCurrent()
        director.consider(moment)
        XCTAssertNil(director.current)
        director.consider(moment)
        XCTAssertNil(director.current)
        director.consider(TipMoment(screen: "metrics"))
        XCTAssertEqual(director.current, .metricsSwipe)
    }

    func testNoFullScreenTileDuringAnActiveTimer() {
        let director = TipDirector()
        director.consider(TipMoment(screen: "exercise", restRunning: true, timedExerciseRunning: true))
        XCTAssertNil(director.current)
        director.consider(TipMoment(screen: "exercise", boxingTimerRunning: true))
        XCTAssertNil(director.current)
    }

    func testHoldTutorialOnlyWhenHistoryExists() {
        XCTAssertFalse(TipDirector.triggers(for: TipMoment(screen: "exercise", hasHistoryRecall: false)).contains(.holdRecall))
        XCTAssertTrue(TipDirector.triggers(for: TipMoment(screen: "exercise", hasHistoryRecall: true)).contains(.holdRecall))
    }

    func testOptionalHintsOnlyWhenWorkoutUsesTheFeature() {
        let strength = TipMoment(screen: "exercise", logKind: .strength)
        XCTAssertFalse(TipDirector.triggers(for: strength).contains(.boxing))
        XCTAssertFalse(TipDirector.triggers(for: strength).contains(.timed))
        XCTAssertFalse(TipDirector.triggers(for: strength).contains(.unilateral))
        XCTAssertFalse(TipDirector.triggers(for: strength).contains(.supersetCrown))
        XCTAssertFalse(TipDirector.triggers(for: strength).contains(.metricsSwipe))
        XCTAssertTrue(TipDirector.triggers(for: TipMoment(screen: "exercise", logKind: .boxing)).contains(.boxing))
        XCTAssertTrue(TipDirector.triggers(for: TipMoment(screen: "exercise", isSuperset: true)).contains(.supersetCrown))
        XCTAssertTrue(TipDirector.triggers(for: TipMoment(screen: "metrics")).contains(.metricsSwipe))
        XCTAssertTrue(TipDirector.triggers(for: TipMoment(screen: "pause")).contains(.pause))
        XCTAssertTrue(TipDirector.triggers(for: TipMoment(screen: "finish")).contains(.finishEarly))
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
        director.consider(TipMoment(screen: "exercise", restRunning: true))
        XCTAssertNil(director.current)
        XCTAssertEqual(engine.restRemaining, restBefore)
    }

    func testSyncedHintOnlyAfterBackendConfirm() {
        let pending = TipDirector.triggers(for: TipMoment(screen: "summary", justFinishedWorkout: true, syncStatus: .pendingSync))
        XCTAssertTrue(pending.contains(.summary))
        XCTAssertTrue(pending.contains(.offline))
        XCTAssertFalse(pending.contains(.synced))
        let synced = TipDirector.triggers(for: TipMoment(screen: "summary", justFinishedWorkout: true, syncStatus: .synced))
        XCTAssertTrue(synced.contains(.synced))
        XCTAssertFalse(synced.contains(.offline))
    }

    func testSkipAllAndReplayFromHelp() {
        let director = TipDirector()
        director.consider(TipMoment(screen: "exercise"))
        director.skipAllTips()
        director.consider(TipMoment(screen: "exercise"))
        XCTAssertNil(director.current)
        XCTAssertNil(director.hint)
        director.replay(.swipeExercises)
        XCTAssertEqual(director.current, .swipeExercises)
        director.dismissCurrent()
        director.replay(.logSet)
        XCTAssertEqual(director.hint, .logSet)
        director.resetAll()
        director.consider(TipMoment(screen: "home"))
        XCTAssertEqual(director.hint, .homeStart)
    }
}
