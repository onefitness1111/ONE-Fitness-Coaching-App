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

    public mutating func adoptAttempt(_ canonicalId: String) {
        guard !canonicalId.isEmpty else { return }
        for index in ops.indices { ops[index].attemptId = canonicalId }
        for index in deadLetters.indices {
            deadLetters[index].op?.attemptId = canonicalId
        }
    }
    public var finishes: [WorkoutLogEntry]
    public var deadLetters: [DeadLetter]
    public var issuedRevision: Int
    public var revisionHighWater: [String: Int]
    public var retryAttempt: Int
    public var nextRetryAt: Date?

    enum CodingKeys: String, CodingKey {
        case clientId, ops, finishes, deadLetters, issuedRevision, revisionHighWater, retryAttempt, nextRetryAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId) ?? ""
        ops = try c.decodeIfPresent([OutboxOp].self, forKey: .ops) ?? []
        finishes = try c.decodeIfPresent([WorkoutLogEntry].self, forKey: .finishes) ?? []
        deadLetters = try c.decodeIfPresent([DeadLetter].self, forKey: .deadLetters) ?? []
        issuedRevision = try c.decodeIfPresent(Int.self, forKey: .issuedRevision) ?? (ops.map(\.revision).max() ?? 0)
        revisionHighWater = try c.decodeIfPresent([String: Int].self, forKey: .revisionHighWater) ?? [:]
        retryAttempt = try c.decodeIfPresent(Int.self, forKey: .retryAttempt) ?? 0
        nextRetryAt = try c.decodeIfPresent(Date.self, forKey: .nextRetryAt)
    }

    public init(
        clientId: String = "",
        ops: [OutboxOp] = [],
        finishes: [WorkoutLogEntry] = [],
        deadLetters: [DeadLetter] = [],
        issuedRevision: Int = 0,
        revisionHighWater: [String: Int] = [:],
        retryAttempt: Int = 0,
        nextRetryAt: Date? = nil
    ) {
        self.clientId = clientId
        self.ops = ops
        self.finishes = finishes
        self.deadLetters = deadLetters
        self.issuedRevision = issuedRevision
        self.revisionHighWater = revisionHighWater
        self.retryAttempt = retryAttempt
        self.nextRetryAt = nextRetryAt
    }

    public var isEmpty: Bool { ops.isEmpty && finishes.isEmpty }

    public mutating func enqueue(_ op: OutboxOp) {
        if deadLetters.contains(where: { letter in
            guard let rejected = letter.op else { return false }
            return WorkoutRules.sameOperation(rejected, op)
        }) {
            return
        }
        ops = WorkoutRules.queueLiveLogOp(ops, op, issued: &issuedRevision, highWater: &revisionHighWater)
    }

    public mutating func absorbEngine(_ engineOps: [OutboxOp], issued: Int, highWater: [String: Int]) {
        issuedRevision = max(issuedRevision, issued)
        for (key, value) in highWater {
            revisionHighWater[key] = max(revisionHighWater[key] ?? 0, value)
        }
        for op in engineOps { enqueue(op) }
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
            sent.contains { WorkoutRules.sameOperation($0, current) }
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

public struct SentStoredRow: @unchecked Sendable {
    public var op: OutboxOp
    public var row: [String: Any]?

    public init(op: OutboxOp, row: [String: Any]?) {
        self.op = op
        self.row = row
    }
}

public struct FlushReport: Sendable {
    public var sentOps: [OutboxOp]
    public var sentFinishes: [String]
    public var sentFinishAcks: [FinishAck]
    public var quarantined: Int
    public var stoppedForRetry: Bool
    public var unauthorized: Bool
    public var lastOutcome: HTTPOutcome?
    public var retryAfterSeconds: Double
    public var sentRows: [SentStoredRow]
    public var storedRows: [[String: Any]] { sentRows.compactMap(\.row) }

    public mutating func merge(_ other: FlushReport) {
        sentOps.append(contentsOf: other.sentOps)
        sentFinishes.append(contentsOf: other.sentFinishes)
        sentFinishAcks.append(contentsOf: other.sentFinishAcks)
        sentRows.append(contentsOf: other.sentRows)
        quarantined += other.quarantined
        stoppedForRetry = stoppedForRetry || other.stoppedForRetry
        unauthorized = unauthorized || other.unauthorized
        if other.lastOutcome != nil { lastOutcome = other.lastOutcome }
        if other.retryAfterSeconds > 0 { retryAfterSeconds = other.retryAfterSeconds }
    }

    public init(
        sentOps: [OutboxOp] = [],
        sentFinishes: [String] = [],
        sentFinishAcks: [FinishAck] = [],
        quarantined: Int = 0,
        stoppedForRetry: Bool = false,
        unauthorized: Bool = false,
        lastOutcome: HTTPOutcome? = nil,
        retryAfterSeconds: Double = 0,
        sentRows: [SentStoredRow] = [],
        storedRows: [[String: Any]] = []
    ) {
        self.sentOps = sentOps
        self.sentFinishes = sentFinishes
        self.sentFinishAcks = sentFinishAcks
        self.quarantined = quarantined
        self.stoppedForRetry = stoppedForRetry
        self.unauthorized = unauthorized
        self.lastOutcome = lastOutcome
        self.retryAfterSeconds = retryAfterSeconds
        if !sentRows.isEmpty {
            self.sentRows = sentRows
        } else {
            self.sentRows = zip(sentOps, storedRows).map { SentStoredRow(op: $0.0, row: $0.1) }
        }
    }
}

public protocol WatchBackend: Sendable {
    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws -> [String: Any]?
    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws
    func loadLiveSets(clientId: String, dayId: String, programId: String, date: String, accessToken: String) async throws -> [[String: Any]]
    func rememberAttempt(_ attemptId: String)
    func openAttempt(clientId: String, date: String, dayId: String, accessToken: String) async throws -> String
    func startAttempt(clientId: String, date: String, dayId: String, programId: String, attemptId: String, accessToken: String) async throws -> String
    func endAttempt(attemptId: String, accessToken: String) async throws
}

public extension WatchBackend {
    func rememberAttempt(_ attemptId: String) {}
    func openAttempt(clientId: String, date: String, dayId: String, accessToken: String) async throws -> String { "" }
    func startAttempt(clientId: String, date: String, dayId: String, programId: String, attemptId: String, accessToken: String) async throws -> String { attemptId }
    func endAttempt(attemptId: String, accessToken: String) async throws {}
}

public extension WatchBackend {
    func loadLiveSets(clientId: String, dayId: String, programId: String, date: String, accessToken: String) async throws -> [[String: Any]] {
        []
    }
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
        var waited = false
        while inFlightClient != nil {
            waited = true
            await withCheckedContinuation { continuation in
                waiters[client, default: []].append(continuation)
            }
        }
        var pending = queue
        if waited, lastClient == client, let lastReport {
            pending.markOpsSent(lastReport.sentOps)
            for ack in lastReport.sentFinishAcks {
                pending.markFinishSent(ack.id, revision: ack.revision)
            }
            if let lastQueue {
                for letter in lastQueue.deadLetters {
                    if let op = letter.op { pending.quarantine(op: op, reason: letter.reason) }
                    if let finish = letter.finish { pending.quarantine(finish: finish, reason: letter.reason) }
                }
            }
            pending.ops.removeAll { op in
                pending.deadLetters.contains { letter in
                    guard let rejected = letter.op else { return false }
                    return WorkoutRules.sameOperation(rejected, op)
                }
            }
            if pending.ops.isEmpty && pending.finishes.isEmpty {
                resumeNextWaiter(client: client)
                return (pending, FlushReport())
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
                let row = try await send(op: op, token: accessToken, backend: backend, includeAttempt: includeAttempt)
                report.sentRows.append(SentStoredRow(op: op, row: row))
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
    ) async throws -> [String: Any]? {
        do {
            return try await backend.upsert(op: op, accessToken: token, includeAttempt: includeAttempt)
        } catch let failure as BackendFailure where failure.outcome == .missingFunction && includeAttempt {
            if op.field == "reps" || op.field == "weight" {
                return try await backend.upsert(op: op, accessToken: token, includeAttempt: false)
            } else {
                throw failure
            }
        }
    }
}
