import Foundation

public struct DeadLetter: Codable, Equatable, Sendable {
    public var op: OutboxOp?
    public var finish: WorkoutLogEntry?
    public var reason: String
    public var at: Date

    public init(op: OutboxOp? = nil, finish: WorkoutLogEntry? = nil, reason: String, at: Date = Date()) {
        self.op = op
        self.finish = finish
        self.reason = reason
        self.at = at
    }
}

/// Durable per-account queue. Several finished workouts can wait at once.
/// A permanently rejected operation is quarantined and does not block later work.
public struct OutboxQueue: Codable, Equatable, Sendable {
    public var clientId: String
    public var ops: [OutboxOp]
    public var finishes: [WorkoutLogEntry]
    public var deadLetters: [DeadLetter]

    public init(
        clientId: String = "",
        ops: [OutboxOp] = [],
        finishes: [WorkoutLogEntry] = [],
        deadLetters: [DeadLetter] = []
    ) {
        self.clientId = clientId
        self.ops = ops
        self.finishes = finishes
        self.deadLetters = deadLetters
    }

    public var isEmpty: Bool { ops.isEmpty && finishes.isEmpty }

    public mutating func enqueue(_ op: OutboxOp) {
        ops = WorkoutRules.queueLiveLogOp(ops, op)
    }

    public mutating func enqueueFinish(_ entry: WorkoutLogEntry) {
        finishes.removeAll { $0.id == entry.id }
        finishes.append(entry)
    }

    public mutating func markOpsSent(_ sent: [OutboxOp]) {
        ops.removeAll { sent.contains($0) }
    }

    public mutating func markFinishSent(_ id: String) {
        finishes.removeAll { $0.id == id }
    }

    public mutating func quarantine(op: OutboxOp, reason: String) {
        ops.removeAll { $0 == op }
        deadLetters.append(DeadLetter(op: op, reason: reason))
    }

    public mutating func quarantine(finish: WorkoutLogEntry, reason: String) {
        finishes.removeAll { $0.id == finish.id }
        deadLetters.append(DeadLetter(finish: finish, reason: reason))
    }
}

public struct FlushReport: Equatable, Sendable {
    public var sentOps: [OutboxOp]
    public var sentFinishes: [String]
    public var quarantined: Int
    public var stoppedForRetry: Bool
    public var unauthorized: Bool
    public var lastOutcome: HTTPOutcome?

    public init(
        sentOps: [OutboxOp] = [],
        sentFinishes: [String] = [],
        quarantined: Int = 0,
        stoppedForRetry: Bool = false,
        unauthorized: Bool = false,
        lastOutcome: HTTPOutcome? = nil
    ) {
        self.sentOps = sentOps
        self.sentFinishes = sentFinishes
        self.quarantined = quarantined
        self.stoppedForRetry = stoppedForRetry
        self.unauthorized = unauthorized
        self.lastOutcome = lastOutcome
    }
}

public protocol WatchBackend: Sendable {
    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws
    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws
}

/// Single-flight flush. Overlapping callers wait for the in-flight pass
/// instead of sending the same operations twice or clearing edits added
/// during transmission.
public actor OutboxFlusher {
    private var inFlight = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var lastQueue: OutboxQueue?
    private var lastReport: FlushReport?

    public init() {}

    public func flush(
        queue: OutboxQueue,
        accessToken: String,
        backend: WatchBackend,
        includeAttempt: Bool
    ) async -> (OutboxQueue, FlushReport) {
        if inFlight {
            await withCheckedContinuation { waiters.append($0) }
            if let lastQueue, let lastReport {
                return (lastQueue, lastReport)
            }
        }
        inFlight = true
        defer {
            inFlight = false
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume() }
        }

        var next = queue
        var report = FlushReport()
        let snapshot = queue.ops
        for op in snapshot {
            do {
                try await send(op: op, token: accessToken, backend: backend, includeAttempt: includeAttempt)
                next.markOpsSent([op])
                report.sentOps.append(op)
                report.lastOutcome = .success
            } catch let failure as BackendFailure {
                report.lastOutcome = failure.outcome
                if failure.outcome.shouldQuarantine {
                    next.quarantine(op: op, reason: failure.outcome.rawValue)
                    report.quarantined += 1
                    continue
                }
                report.stoppedForRetry = true
                report.unauthorized = failure.outcome == .unauthorized
                lastQueue = next
                lastReport = report
                return (next, report)
            } catch {
                report.stoppedForRetry = true
                report.lastOutcome = .network
                lastQueue = next
                lastReport = report
                return (next, report)
            }
        }

        let finishes = next.finishes
        for entry in finishes {
            do {
                try await backend.appendWorkoutLog(clientId: queue.clientId, entry: entry, accessToken: accessToken)
                next.markFinishSent(entry.id)
                report.sentFinishes.append(entry.id)
                report.lastOutcome = .success
            } catch let failure as BackendFailure {
                report.lastOutcome = failure.outcome
                if failure.outcome.shouldQuarantine {
                    next.quarantine(finish: entry, reason: failure.outcome.rawValue)
                    report.quarantined += 1
                    continue
                }
                report.stoppedForRetry = true
                report.unauthorized = failure.outcome == .unauthorized
                lastQueue = next
                lastReport = report
                return (next, report)
            } catch {
                report.stoppedForRetry = true
                report.lastOutcome = .network
                lastQueue = next
                lastReport = report
                return (next, report)
            }
        }
        lastQueue = next
        lastReport = report
        return (next, report)
    }

    private func send(
        op: OutboxOp,
        token: String,
        backend: WatchBackend,
        includeAttempt: Bool
    ) async throws {
        do {
            try await backend.upsert(op: op, accessToken: token, includeAttempt: includeAttempt)
        } catch let failure as BackendFailure where failure.outcome == .missingFunction && includeAttempt {
            if op.field == "reps" || op.field == "weight" {
                try await backend.upsert(op: op, accessToken: token, includeAttempt: false)
            }
            // Time and distance stay in the finished log until the migration.
        }
    }
}
