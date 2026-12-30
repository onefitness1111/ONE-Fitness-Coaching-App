import XCTest
@testable import ONEFitnessWorkoutKit

final class TimedBoxingTests: XCTestCase {
    func testStopEarlyLogsActualElapsedSeconds() {
        XCTAssertEqual(TimedSetClock.elapsedSeconds(prescribed: 40, remaining: 28), 12)
        XCTAssertEqual(
            TimedSetClock.loggedSeconds(
                prescribed: 40,
                remaining: 28,
                draftSeconds: 12,
                timerRunning: false,
                timerStarted: true
            ),
            12
        )
    }

    func testManualCrownDurationLogsWithoutACompletedCountdown() {
        XCTAssertEqual(
            TimedSetClock.loggedSeconds(
                prescribed: 40,
                remaining: nil,
                draftSeconds: 25,
                timerRunning: false,
                timerStarted: false
            ),
            25
        )
    }

    func testPauseClockKeepsWristDownElapsedTime() {
        var session = BoxingSession(clock: BoxingDayClock(totalRounds: 2, roundSeconds: 30, breakSeconds: 10))
        let start = Date()
        session.start(now: start)
        session.pauseClock(now: start.addingTimeInterval(8))
        XCTAssertFalse(session.running)
        XCTAssertNil(session.endsAt)
        XCTAssertEqual(session.secondsLeft, 22)
        session.resumeClock(now: start.addingTimeInterval(20))
        XCTAssertEqual(session.secondsLeft, 22)
        XCTAssertNotNil(session.endsAt)
    }

    func testFinishedRoundCountSurvivesAddRound() {
        var session = BoxingSession(clock: BoxingDayClock(totalRounds: 2, roundSeconds: 30, breakSeconds: 10))
        session.start()
        session.completeCurrentRound()
        session.addRound(to: "boxing")
        XCTAssertEqual(session.finishedRounds, 1)
        XCTAssertEqual(session.roundsByExercise["boxing"], 1)
    }
}
