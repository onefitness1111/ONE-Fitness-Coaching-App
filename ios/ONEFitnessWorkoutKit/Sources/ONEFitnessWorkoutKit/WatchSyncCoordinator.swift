import Foundation

public struct WatchAccount: Equatable, Sendable {
    public var clientId: String
    public var generation: Int
    public var attemptId: String

    public init(clientId: String = "", generation: Int = 0, attemptId: String = "") {
        self.clientId = clientId
        self.generation = generation
        self.attemptId = attemptId
    }
}

public enum IdentityCheck: Equatable, Sendable {
    case accepted
    case rejected
    case unavailable
}

public struct PendingStart: Codable, Equatable, Sendable {
    public var programId: String
    public var dayId: String
    public var attemptId: String
    public var clientId: String
    public var generation: Int

    public init(programId: String, dayId: String, attemptId: String, clientId: String, generation: Int) {
        self.programId = programId
        self.dayId = dayId
        self.attemptId = attemptId
        self.clientId = clientId
        self.generation = generation
    }
}

/// Production sync rules. WatchSessionStore calls this same object.
/// Tests drive it with an injected backend and delayed transport.
public final class WatchSyncCoordinator: @unchecked Sendable {
    public private(set) var account = WatchAccount()
    public var queue = OutboxQueue()
    public var pendingStart: PendingStart?
    public var snapshot: SessionSnapshot?
    public var syncStatus: SyncStatus = .savedLocally
    public var vault: AccountVault?
    private let flusher = OutboxFlusher()
    private var flushing = false
    private var flushWaiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func setRetrySleep(_ sleep: @escaping @Sendable (Double) async -> Void) async {
        await flusher.setSleep(sleep)
    }

    public static func tokenSubject(_ jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload.append("=") }
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let subject = json["sub"] as? String,
              !subject.isEmpty else { return nil }
        return subject
    }

    public static func acceptAuth(clientId: String, accessToken: String, serverUserId: String?) -> Bool {
        guard !clientId.isEmpty, let subject = tokenSubject(accessToken), subject == clientId else {
            return false
        }
        if let serverUserId, !serverUserId.isEmpty, serverUserId != clientId {
            return false
        }
        return true
    }

    /// Network failure is unavailable, not a sign-out. Only a definite
    /// rejection or a subject mismatch signs the watch out.
    public static func identityResult(clientId: String, accessToken: String, serverUserId: String?, transportFailed: Bool, authRejected: Bool) -> IdentityCheck {
        if transportFailed { return .unavailable }
        if authRejected { return .rejected }
        return acceptAuth(clientId: clientId, accessToken: accessToken, serverUserId: serverUserId) ? .accepted : .rejected
    }

    public static func acceptMessage(senderClientId: String, currentClientId: String) -> Bool {
        !senderClientId.isEmpty && senderClientId == currentClientId
    }

    public static func acceptAsyncResult(started: WatchAccount, current: WatchAccount) -> Bool {
        started.clientId == current.clientId
            && started.generation == current.generation
            && started.attemptId == current.attemptId
    }

    /// Flush acks belong to the account generation, even after the attempt is cleared.
    public static func acceptFlushResult(started: WatchAccount, current: WatchAccount) -> Bool {
        started.clientId == current.clientId && started.generation == current.generation
    }

    /// Bind first, then restore that account's durable queue. A new
    /// coordinator never clears a restored queue.
    public func restore(vault: AccountVault, generation: Int, attemptId: String = "") {
        self.vault = vault
        let clientId = vault.loadClientId()
        guard !clientId.isEmpty else {
            account = WatchAccount()
            queue = OutboxQueue()
            pendingStart = nil
            snapshot = nil
            syncStatus = .savedLocally
            return
        }
        bind(clientId: clientId, generation: generation, attemptId: attemptId, restored: vault.loadOutbox(clientId: clientId))
        pendingStart = vault.loadPendingStart(clientId: clientId)
        snapshot = vault.loadSnapshot(clientId: clientId)
        refreshStatus(pendingEngineOps: snapshot?.pendingOps.isEmpty == false)
    }

    public func bind(clientId: String, generation: Int, attemptId: String, restored: OutboxQueue? = nil) {
        if account.clientId != clientId {
            pendingStart = pendingStart?.clientId == clientId ? pendingStart : nil
        }
        if let restored, restored.clientId == clientId {
            queue = restored
        } else if queue.clientId != clientId {
            if let vault, !clientId.isEmpty {
                queue = vault.loadOutbox(clientId: clientId)
            } else {
                queue = OutboxQueue(clientId: clientId)
            }
        }
        account = WatchAccount(clientId: clientId, generation: generation, attemptId: attemptId)
        persistQueue()
    }

    public func rememberPendingStart(_ start: PendingStart) {
        guard start.clientId == account.clientId, start.generation == account.generation else { return }
        pendingStart = start
        vault?.savePendingStart(start)
    }

    public func takePendingStart(clientId: String, generation: Int) -> PendingStart? {
        guard let pendingStart,
              pendingStart.clientId == clientId,
              pendingStart.generation == generation else {
            return nil
        }
        self.pendingStart = nil
        vault?.clearPendingStart(clientId: clientId)
        return pendingStart
    }

    public func enqueue(_ op: OutboxOp) {
        queue.clientId = account.clientId
        queue.enqueue(op)
        persistQueue()
        refreshStatus(pendingEngineOps: true)
    }

    public func enqueueFinish(_ entry: WorkoutLogEntry) {
        queue.clientId = account.clientId
        queue.enqueueFinish(entry)
        persistQueue()
        refreshStatus(pendingEngineOps: false)
    }

    public func enqueuePending(_ ops: [OutboxOp]) {
        for op in ops { enqueue(op) }
    }

    public func persistSnapshot(_ snapshot: SessionSnapshot) {
        guard snapshot.clientId == account.clientId else { return }
        self.snapshot = snapshot
        vault?.saveSnapshot(snapshot, clientId: snapshot.clientId)
    }

    public func isolateForSignOut() {
        persistQueue()
        if let snapshot { vault?.saveSnapshot(snapshot, clientId: account.clientId) }
        account = WatchAccount()
        queue = OutboxQueue()
        pendingStart = nil
        snapshot = nil
        syncStatus = .savedLocally
        vault?.clearActiveClientMarker()
    }

    public func refreshStatus(pendingEngineOps: Bool, capabilityOn: Bool = true, unauthorized: Bool = false) {
        if unauthorized {
            syncStatus = .actionRequired
            return
        }
        if !queue.deadLetters.isEmpty {
            syncStatus = .actionRequired
            return
        }
        if !capabilityOn && (!queue.isEmpty || pendingEngineOps) {
            syncStatus = .pendingSync
            return
        }
        if queue.isEmpty && !pendingEngineOps {
            syncStatus = queue.clientId.isEmpty ? .savedLocally : .synced
            return
        }
        syncStatus = .pendingSync
    }

    /// Flush a snapshot, then remove only acknowledged items from the current queue.
    /// A finish or edit added while the upload is in flight stays queued.
    /// An older finish revision cannot acknowledge a newer finish of the same id.
    @discardableResult
    public func flush(accessToken: String, backend: WatchBackend, includeAttempt: Bool) async -> FlushReport {
        let expected = account
        let token = accessToken
        while flushing {
            await withCheckedContinuation { flushWaiters.append($0) }
            if account.clientId != expected.clientId || account.generation != expected.generation {
                resumeNextFlushWaiter()
                return FlushReport()
            }
        }
        if account.clientId != expected.clientId || account.generation != expected.generation {
            resumeNextFlushWaiter()
            return FlushReport()
        }
        if let subject = Self.tokenSubject(token), subject != expected.clientId {
            resumeNextFlushWaiter()
            return FlushReport()
        }
        flushing = true
        defer {
            flushing = false
            resumeNextFlushWaiter()
        }
        let started = account
        let snapshot = queue
        let (flushed, report) = await flusher.flush(
            queue: snapshot,
            accessToken: token,
            backend: backend,
            includeAttempt: includeAttempt
        )
        guard Self.acceptFlushResult(started: started, current: account) else {
            return report
        }
        queue.markOpsSent(report.sentOps)
        for ack in report.sentFinishAcks {
            queue.markFinishSent(ack.id, revision: ack.revision)
        }
        applyQuarantine(from: flushed)
        queue.retryAttempt = report.stoppedForRetry ? max(queue.retryAttempt, 1) : 0
        queue.nextRetryAt = report.stoppedForRetry ? Date().addingTimeInterval(report.retryAfterSeconds) : nil
        persistQueue()
        refreshStatus(pendingEngineOps: false, capabilityOn: includeAttempt, unauthorized: report.unauthorized)
        return report
    }

    private func resumeNextFlushWaiter() {
        if !flushWaiters.isEmpty {
            flushWaiters.removeFirst().resume()
        }
    }

    public func applyQuarantine(from flushed: OutboxQueue) {
        for letter in flushed.deadLetters where !queue.deadLetters.contains(letter) {
            if let op = letter.op { queue.quarantine(op: op, reason: letter.reason) }
            if let finish = letter.finish { queue.quarantine(finish: finish, reason: letter.reason) }
        }
        persistQueue()
    }

    private func persistQueue() {
        guard !queue.clientId.isEmpty else { return }
        vault?.saveOutbox(queue)
    }
}
