import Foundation

/// Day-level boxing clock matching the iPhone: finished rounds only.
/// Skipping a round or ending mid-round does not count that round.
public struct BoxingSession: Codable, Equatable, Sendable {
    public var clock: BoxingDayClock
    public var round: Int
    public var secondsLeft: Int
    public var phase: String
    public var running: Bool
    public var finishedRounds: Int
    public var roundsByExercise: [String: Int]
    public var endsAt: Date?

    public init(clock: BoxingDayClock) {
        self.clock = clock
        self.round = 1
        self.secondsLeft = clock.roundSeconds
        self.phase = "idle"
        self.running = false
        self.finishedRounds = 0
        self.roundsByExercise = [:]
        self.endsAt = nil
    }

    public mutating func start(now: Date = Date()) {
        round = 1
        phase = "work"
        secondsLeft = clock.roundSeconds
        running = true
        endsAt = now.addingTimeInterval(TimeInterval(clock.roundSeconds))
    }

    public mutating func tick(now: Date = Date()) {
        guard running else { return }
        if let endsAt {
            secondsLeft = max(0, Int(ceil(endsAt.timeIntervalSince(now))))
        } else {
            secondsLeft -= 1
        }
        if secondsLeft > 0 { return }
        completeCurrentRound(now: now)
    }

    /// Manual completion. A round still in progress can be marked finished.
    public mutating func completeCurrentRound(now: Date = Date()) {
        if phase == "done" { return }
        guard phase == "work" || phase == "idle" else {
            advanceAfterBreak(now: now)
            return
        }
        finishedRounds += 1
        if round >= clock.totalRounds {
            secondsLeft = 0
            running = false
            phase = "done"
            endsAt = nil
            return
        }
        phase = "break"
        secondsLeft = clock.breakSeconds
        running = true
        endsAt = now.addingTimeInterval(TimeInterval(clock.breakSeconds))
    }

    public mutating func skipBreak(now: Date = Date()) {
        guard phase == "break" else { return }
        advanceAfterBreak(now: now)
    }

    /// Skipping a round in progress does not count it.
    public mutating func skipWorkWithoutCounting(now: Date = Date()) {
        guard phase == "work" else { return }
        if round >= clock.totalRounds {
            secondsLeft = 0
            running = false
            phase = "done"
            endsAt = nil
            return
        }
        phase = "break"
        secondsLeft = clock.breakSeconds
        running = true
        endsAt = now.addingTimeInterval(TimeInterval(clock.breakSeconds))
    }

    public mutating func addRound(to exerciseId: String) {
        roundsByExercise[exerciseId, default: 0] += 1
    }

    private mutating func advanceAfterBreak(now: Date = Date()) {
        round += 1
        phase = "work"
        secondsLeft = clock.roundSeconds
        running = true
        endsAt = now.addingTimeInterval(TimeInterval(clock.roundSeconds))
    }

    public mutating func pauseClock(now: Date = Date()) {
        if let endsAt {
            secondsLeft = max(0, Int(ceil(endsAt.timeIntervalSince(now))))
        }
        running = false
        self.endsAt = nil
    }

    public mutating func resumeClock(now: Date = Date()) {
        guard phase == "work" || phase == "break" else { return }
        running = true
        endsAt = now.addingTimeInterval(TimeInterval(max(0, secondsLeft)))
    }
}
