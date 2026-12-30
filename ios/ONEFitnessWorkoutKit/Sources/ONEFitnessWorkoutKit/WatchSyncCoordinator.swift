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

/// Production sync rules. WatchSessionStore calls this same object.
/// Tests drive it with an injected backend and delayed transport.
public final class WatchSyncCoordinator: @unchecked Sendable {
    public private(set) var account = WatchAccount()
    public var queue = OutboxQueue()
    private let flusher = OutboxFlusher()

    public init() {}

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
            && (started.attemptId.isEmpty || current.attemptId.isEmpty || started.attemptId == current.attemptId)
    }

    public func bind(clientId: String, generation: Int, attemptId: String, restored: OutboxQueue? = nil) {
        if let restored, restored.clientId == clientId {
            queue = restored
        } else if account.clientId != clientId {
            queue = OutboxQueue(clientId: clientId)
        }
        account = WatchAccount(clientId: clientId, generation: generation, attemptId: attemptId)
    }

    public func enqueue(_ op: OutboxOp) {
        queue.clientId = account.clientId
        queue.enqueue(op)
    }

    public func enqueueFinish(_ entry: WorkoutLogEntry) {
        queue.clientId = account.clientId
        queue.enqueueFinish(entry)
    }

    public func enqueuePending(_ ops: [OutboxOp]) {
        for op in ops { enqueue(op) }
    }

    /// Flush a snapshot, then remove only acknowledged items from the current queue.
    /// A finish or edit added while the upload is in flight stays queued.
    @discardableResult
    public func flush(accessToken: String, backend: WatchBackend, includeAttempt: Bool) async -> FlushReport {
        let started = account
        let snapshot = queue
        let (flushed, report) = await flusher.flush(
            queue: snapshot,
            accessToken: accessToken,
            backend: backend,
            includeAttempt: includeAttempt
        )
        guard Self.acceptAsyncResult(started: started, current: account) else {
            return report
        }
        queue.markOpsSent(report.sentOps)
        for id in report.sentFinishes {
            queue.markFinishSent(id)
        }
        for letter in flushed.deadLetters where !queue.deadLetters.contains(letter) {
            if let op = letter.op { queue.quarantine(op: op, reason: letter.reason) }
            if let finish = letter.finish { queue.quarantine(finish: finish, reason: letter.reason) }
        }
        return report
    }
}
