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

public struct FinishAck: Equatable, Sendable {
    public var id: String
    public var revision: Int

    public init(id: String, revision: Int) {
        self.id = id
        self.revision = revision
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
        var next = entry
        if let previous = finishes.first(where: { $0.id == entry.id }) {
            next.revision = max(previous.revision, entry.revision) + 1
        } else if next.revision < 1 {
            next.revision = 1
        }
        finishes.removeAll { $0.id == entry.id }
        finishes.append(next)
    }

    public mutating func markOpsSent(_ sent: [OutboxOp]) {
        ops.removeAll { current in
            sent.contains { $0.opId == current.opId && $0.revision == current.revision }
        }
    }

    public mutating func markFinishSent(_ id: String, revision: Int) {
        finishes.removeAll { $0.id == id && $0.revision == revision }
    }

    public mutating func markFinishSent(_ id: String) {
        if let current = finishes.first(where: { $0.id == id }) {
            markFinishSent(id, revision: current.revision)
        }
    }

    public mutating func quarantine(op: OutboxOp, reason: String) {
        ops.removeAll { $0.opId == op.opId && $0.revision == op.revision }
        deadLetters.append(DeadLetter(op: op, reason: reason))
    }

    public mutating func quarantine(finish: WorkoutLogEntry, reason: String) {
        finishes.removeAll { $0.id == finish.id && $0.revision == finish.revision }
        deadLetters.append(DeadLetter(finish: finish, reason: reason))
    }
}

public struct FlushReport: Equatable, Sendable {
    public var sentOps: [OutboxOp]
    public var sentFinishes: [String]
    public var sentFinishAcks: [FinishAck]
    public var quarantined: Int
    public var stoppedForRetry: Bool
    public var unauthorized: Bool
    public var lastOutcome: HTTPOutcome?
    public var retryAfterSeconds: Double

    public init(
        sentOps: [OutboxOp] = [],
        sentFinishes: [String] = [],
        sentFinishAcks: [FinishAck] = [],
        quarantined: Int = 0,
        stoppedForRetry: Bool = false,
        unauthorized: Bool = false,
        lastOutcome: HTTPOutcome? = nil,
        retryAfterSeconds: Double = 0
    ) {
        self.sentOps = sentOps
        self.sentFinishes = sentFinishes
        self.sentFinishAcks = sentFinishAcks
        self.quarantined = quarantined
        self.stoppedForRetry = stoppedForRetry
        self.unauthorized = unauthorized
        self.lastOutcome = lastOutcome
        self.retryAfterSeconds = retryAfterSeconds
    }
}

public protocol WatchBackend: Sendable {
    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws
    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws
}

/// Single-flight flush per account. Overlapping callers wait, then the
/// coordinator merges acknowledgements into the current queue. A waiter
/// never receives another account's report as its own result.
public actor OutboxFlusher {
    private var inFlightClient: String?
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var lastClient: String?
    private var lastQueue: OutboxQueue?
    private var lastReport: FlushReport?
    public var retryAttempt = 0
    public var sleep: @Sendable (Double) async -> Void = { seconds in
        let nanos = UInt64(max(0, seconds) * 1_000_000_000)
        if nanos > 0 { try? await Task.sleep(nanoseconds: nanos) }
    }

    public init() {}

    public func setSleep(_ sleep: @escaping @Sendable (Double) async -> Void) {
        self.sleep = sleep
    }

    private func resumeNextWaiter(client: String) {
        if var pending = waiters[client], !pending.isEmpty {
            let next = pending.removeFirst()
            waiters[client] = pending.isEmpty ? nil : pending
            next.resume()
        } else if let nextClient = waiters.keys.first, var nextWaiters = waiters[nextClient], !nextWaiters.isEmpty {
            let next = nextWaiters.removeFirst()
            waiters[nextClient] = nextWaiters.isEmpty ? nil : nextWaiters
            next.resume()
        }
    }

    public static func backoffSeconds(attempt: Int) -> Double {
        min(32, pow(2.0, Double(max(0, attempt))))
    }

    public func flush(
        queue: OutboxQueue,
        accessToken: String,
        backend: WatchBackend,
        includeAttempt: Bool
    ) async -> (OutboxQueue, FlushReport) {
        let client = queue.clientId
        while inFlightClient != nil {
            await withCheckedContinuation { continuation in
                waiters[client, default: []].append(continuation)
            }
        }
        var pending = queue
        if lastClient == client, let lastReport {
            pending.markOpsSent(lastReport.sentOps)
            for ack in lastReport.sentFinishAcks {
                pending.markFinishSent(ack.id, revision: ack.revision)
            }
            if pending.ops.isEmpty && pending.finishes.isEmpty {
                resumeNextWaiter(client: client)
                return (pending, lastReport)
            }
        }
        inFlightClient = client
        defer {
            inFlightClient = nil
            resumeNextWaiter(client: client)
        }

        var next = pending
        var report = FlushReport()
        let snapshot = pending.ops
        for op in snapshot {
            do {
                try await send(op: op, token: accessToken, backend: backend, includeAttempt: includeAttempt)
                next.markOpsSent([op])
                report.sentOps.append(op)
                report.lastOutcome = .success
                retryAttempt = 0
            } catch let failure as BackendFailure {
                report.lastOutcome = failure.outcome
                if failure.outcome.shouldQuarantine {
                    next.quarantine(op: op, reason: failure.outcome.rawValue)
                    report.quarantined += 1
                    continue
                }
                if failure.outcome != .unauthorized {
                    retryAttempt += 1
                    report.retryAfterSeconds = Self.backoffSeconds(attempt: retryAttempt)
                    await sleep(report.retryAfterSeconds)
                }
                report.stoppedForRetry = true
                report.unauthorized = failure.outcome == .unauthorized
                lastClient = client
                lastQueue = next
                lastReport = report
                return (next, report)
            } catch {
                retryAttempt += 1
                report.retryAfterSeconds = Self.backoffSeconds(attempt: retryAttempt)
                await sleep(report.retryAfterSeconds)
                report.stoppedForRetry = true
                report.lastOutcome = .network
                lastClient = client
                lastQueue = next
                lastReport = report
                return (next, report)
            }
        }

        let finishes = next.finishes
        for entry in finishes {
            do {
                try await backend.appendWorkoutLog(clientId: queue.clientId, entry: entry, accessToken: accessToken)
                next.markFinishSent(entry.id, revision: entry.revision)
                report.sentFinishes.append(entry.id)
                report.sentFinishAcks.append(FinishAck(id: entry.id, revision: entry.revision))
                report.lastOutcome = .success
                retryAttempt = 0
            } catch let failure as BackendFailure {
                report.lastOutcome = failure.outcome
                if failure.outcome.shouldQuarantine {
                    next.quarantine(finish: entry, reason: failure.outcome.rawValue)
                    report.quarantined += 1
                    continue
                }
                if failure.outcome != .unauthorized {
                    retryAttempt += 1
                    report.retryAfterSeconds = Self.backoffSeconds(attempt: retryAttempt)
                    await sleep(report.retryAfterSeconds)
                }
                report.stoppedForRetry = true
                report.unauthorized = failure.outcome == .unauthorized
                lastClient = client
                lastQueue = next
                lastReport = report
                return (next, report)
            } catch {
                retryAttempt += 1
                report.retryAfterSeconds = Self.backoffSeconds(attempt: retryAttempt)
                await sleep(report.retryAfterSeconds)
                report.stoppedForRetry = true
                report.lastOutcome = .network
                lastClient = client
                lastQueue = next
                lastReport = report
                return (next, report)
            }
        }
        lastClient = client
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
            } else {
                throw failure
            }
        }
    }
}
