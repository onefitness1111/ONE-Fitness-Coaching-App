import Foundation

/// Day-level boxing clock matching the iPhone: finished rounds only.
/// Skipping a round or ending mid-round does not count that round.
public struct BoxingSession: Equatable, Sendable {
    public var clock: BoxingDayClock
    public var round: Int
    public var secondsLeft: Int
    public var phase: String
    public var running: Bool
    public var finishedRounds: Int
    public var roundsByExercise: [String: Int]

    public init(clock: BoxingDayClock) {
        self.clock = clock
        self.round = 1
        self.secondsLeft = clock.roundSeconds
        self.phase = "idle"
        self.running = false
        self.finishedRounds = 0
        self.roundsByExercise = [:]
    }

    public mutating func start() {
        round = 1
        phase = "work"
        secondsLeft = clock.roundSeconds
        running = true
    }

    public mutating func tick() {
        guard running else { return }
        secondsLeft -= 1
        if secondsLeft > 0 { return }
        completeCurrentRound()
    }

    /// Manual completion. A round still in progress can be marked finished.
    public mutating func completeCurrentRound() {
        guard phase == "work" || phase == "idle" else {
            advanceAfterBreak()
            return
        }
        finishedRounds += 1
        if round >= clock.totalRounds {
            secondsLeft = 0
            running = false
            phase = "done"
            return
        }
        phase = "break"
        secondsLeft = clock.breakSeconds
        running = true
    }

    public mutating func skipBreak() {
        guard phase == "break" else { return }
        advanceAfterBreak()
    }

    /// Skipping a round in progress does not count it.
    public mutating func skipWorkWithoutCounting() {
        guard phase == "work" else { return }
        if round >= clock.totalRounds {
            secondsLeft = 0
            running = false
            phase = "done"
            return
        }
        phase = "break"
        secondsLeft = clock.breakSeconds
        running = true
    }

    public mutating func addRound(to exerciseId: String) {
        roundsByExercise[exerciseId, default: 0] += 1
    }

    private mutating func advanceAfterBreak() {
        round += 1
        phase = "work"
        secondsLeft = clock.roundSeconds
        running = true
    }
}
