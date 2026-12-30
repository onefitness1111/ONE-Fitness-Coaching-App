import Foundation

/// Production watch sync, persistence, rejection, restore, account switch,
/// and phone-start. WatchSessionStore calls this same object.
public final class WatchRuntime: @unchecked Sendable {
    public var engine = SessionEngine()
    public var programs: [SavedProgram] = []
    public var history: [WorkoutLogEntry] = []
    public var clientId = ""
    public var signedIn = false
    public var generation = 0
    public var syncStatus: SyncStatus = .savedLocally
    public var statusMessage: String?
    public var boxing: BoxingSession?
    public var handoffFromPhone = false
    public let sync = WatchSyncCoordinator()
    public var vault: AccountVault
    public var backend: WatchBackend
    public var health: WatchHealthRecording
    public var token: () -> String?
    public var now: () -> Date
    public var capabilityOn: () -> Bool

    public init(
        storage: WatchStorage,
        backend: WatchBackend,
        health: WatchHealthRecording,
        token: @escaping () -> String?,
        now: @escaping () -> Date = Date.init,
        capabilityOn: @escaping () -> Bool = { true }
    ) {
        self.vault = AccountVault(storage: storage)
        self.backend = backend
        self.health = health
        self.token = token
        self.now = now
        self.capabilityOn = capabilityOn
        self.sync.vault = vault
    }

    public func applyAuth(clientId: String, accessToken: String) {
        guard WatchSyncCoordinator.acceptAuth(clientId: clientId, accessToken: accessToken, serverUserId: nil) else { return }
        if !self.clientId.isEmpty, self.clientId != clientId {
            persist()
            generation += 1
            engine = SessionEngine()
            programs = []
            history = []
            boxing = nil
            sync.queue = OutboxQueue(clientId: clientId)
        }
        self.clientId = clientId
        signedIn = true
        vault.saveClientId(clientId)
        restore()
        sync.bind(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "", restored: sync.queue)
    }

    public func signOut() {
        persist()
        generation += 1
        signedIn = false
        clientId = ""
        engine = SessionEngine()
        programs = []
        history = []
        boxing = nil
        sync.isolateForSignOut()
        vault.clearActiveClientMarker()
        health.end(attemptId: "")
    }

    public func start(program: SavedProgram, day: ProgramDay, attemptId: String? = nil) {
        let attempt = WorkoutAttempt(
            id: attemptId ?? UUID().uuidString,
            clientId: clientId,
            programId: program.id,
            dayId: day.id
        )
        if let clock = day.boxing {
            boxing = BoxingSession(clock: clock)
        } else {
            boxing = nil
        }
        engine.start(program: program, day: day, attempt: attempt, history: history, clientId: clientId)
        handoffFromPhone = attemptId != nil
        persist()
        health.start(attemptId: attempt.id, activity: HealthDecision.activity(for: day))
    }

    public func applyRemoteStart(programId: String, dayId: String, attemptId: String, senderClientId: String) {
        guard WatchSyncCoordinator.acceptMessage(senderClientId: senderClientId, currentClientId: clientId) else { return }
        guard let program = programs.first(where: { $0.id == programId }),
              let day = program.programDays.first(where: { $0.id == dayId }) else {
            sync.rememberPendingStart(PendingStart(
                programId: programId,
                dayId: dayId,
                attemptId: attemptId,
                clientId: senderClientId,
                generation: generation
            ))
            return
        }
        if engine.attempt?.id == attemptId, engine.phase == .active || engine.phase == .paused { return }
        start(program: program, day: day, attemptId: attemptId)
    }

    public func persist() {
        guard !clientId.isEmpty else { return }
        sync.bind(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "", restored: sync.queue)
        var snap = engine.snapshot()
        snap.boxing = boxing
        vault.saveSnapshot(snap, clientId: clientId)
        sync.persistSnapshot(snap)
        sync.queue.clientId = clientId
        let rejected = sync.queue.deadLetters.compactMap(\.op)
        engine.dropRejected(rejected)
        sync.queue.absorbEngine(engine.pendingOps, issued: engine.issuedRevision, highWater: engine.revisionHighWater)
        vault.saveOutbox(sync.queue)
        vault.savePrograms(programs, history: history, clientId: clientId)
        vault.savePrefs(engine.prefs, clientId: clientId)
    }

    public func restore() {
        guard !clientId.isEmpty else { return }
        programs = vault.loadPrograms(clientId: clientId)
        history = vault.loadHistory(clientId: clientId)
        if let snap = vault.loadSnapshot(clientId: clientId), snap.clientId == clientId, snap.phase != .idle {
            engine.restore(snap)
            boxing = snap.boxing
        }
        sync.queue = vault.loadOutbox(clientId: clientId)
        engine.dropRejected(sync.queue.deadLetters.compactMap(\.op))
        sync.bind(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "", restored: sync.queue)
        refreshStatus()
    }

    @discardableResult
    public func flush() async -> FlushReport {
        let startedGeneration = generation
        let startedClient = clientId
        let startedAttempt = engine.attempt?.id ?? ""
        sync.bind(clientId: clientId, generation: generation, attemptId: startedAttempt, restored: sync.queue)
        engine.dropRejected(sync.queue.deadLetters.compactMap(\.op))
        sync.enqueuePending(engine.pendingOps)
        persist()
        guard signedIn, let access = token(), !access.isEmpty else { return FlushReport() }
        guard capabilityOn() else {
            syncStatus = .pendingSync
            return FlushReport(stoppedForRetry: true)
        }
        let report = await sync.flush(accessToken: access, backend: backend, includeAttempt: true)
        guard generation == startedGeneration, clientId == startedClient else { return report }
        if startedAttempt.isEmpty || engine.attempt?.id == startedAttempt {
            engine.markSynced(sent: report.sentOps)
            engine.dropRejected(sync.queue.deadLetters.compactMap(\.op))
            for (index, row) in report.storedRows.enumerated() {
                applyStoredRow(row, submitted: index < report.sentOps.count ? report.sentOps[index] : nil)
            }
        }
        if report.unauthorized {
            syncStatus = .actionRequired
            statusMessage = "Reconnect iPhone"
        } else {
            refreshStatus()
        }
        persist()
        if !report.stoppedForRetry, !sync.queue.ops.isEmpty || !sync.queue.finishes.isEmpty {
            return await flush()
        }
        return report
    }

    public func applyStoredRow(_ row: [String: Any], submitted: OutboxOp?) {
        var payload = row
        if payload["exercise_name"] == nil, let submitted {
            payload["exercise_name"] = submitted.exerciseId
        }
        if payload["set_num"] == nil, let submitted {
            payload["set_num"] = submitted.setNum
        }
        guard let parsed = LiveSetRow.parse(payload) else { return }
        let exerciseId = engine.exercises.first(where: {
            $0.id == parsed.exerciseName || $0.exerciseId == parsed.exerciseName || $0.name == parsed.exerciseName
        })?.id ?? parsed.exerciseName
        engine.applyAuthoritative(row: parsed, exerciseId: exerciseId)
    }

    public func refreshStatus() {
        sync.refreshStatus(
            pendingEngineOps: !engine.pendingOps.isEmpty,
            capabilityOn: capabilityOn(),
            unauthorized: false
        )
        syncStatus = sync.syncStatus
    }
}
