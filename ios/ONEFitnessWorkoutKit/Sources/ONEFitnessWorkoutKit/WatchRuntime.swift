import Foundation

/// Production watch sync, persistence, rejection, restore, account switch,
/// timers, finish, and phone-start. WatchSessionStore only forwards here.
public final class WatchRuntime: @unchecked Sendable {
    public var engine = SessionEngine()
    public var programs: [SavedProgram] = []
    public var history: [WorkoutLogEntry] = []
    public var library = ExerciseLibrary()
    public var clientId = ""
    public var signedIn = false
    public var generation = 0
    public var syncStatus: SyncStatus = .savedLocally
    public var statusMessage: String?
    public var boxing: BoxingSession?
    public var handoffFromPhone = false
    public var exerciseTimerSeconds: Int?
    public var exerciseTimerRunning = false
    public var exerciseTimerEndsAt: Date?
    public let sync = WatchSyncCoordinator()
    public var vault: AccountVault
    public var backend: WatchBackend
    public var health: WatchHealthRecording
    public var token: () -> String?
    public var now: () -> Date
    public var capabilityOn: () -> Bool
    private var flushDepth = 0
    private var flushInFlight = false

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
        self.library = vault.loadLibrary()
    }

    public func applyAuth(clientId: String, accessToken: String, prefs: WeightLoggingPrefs? = nil) {
        guard WatchSyncCoordinator.acceptAuth(clientId: clientId, accessToken: accessToken, serverUserId: nil) else { return }
        let switching = !self.clientId.isEmpty && self.clientId != clientId
        if switching {
            persist()
            generation += 1
            engine = SessionEngine()
            programs = []
            history = []
            boxing = nil
            clearExerciseTimer()
            sync.queue = OutboxQueue(clientId: clientId)
        }
        self.clientId = clientId
        signedIn = true
        vault.saveClientId(clientId)
        restore()
        if let prefs {
            engine.prefs = prefs
            vault.savePrefs(prefs, clientId: clientId)
        } else if let saved = vault.loadPrefs(clientId: clientId) {
            engine.prefs = saved
        }
        sync.bind(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "", restored: sync.queue)
        if let pending = sync.takePendingStart(clientId: clientId, generation: generation) {
            applyRemoteStart(
                programId: pending.programId,
                dayId: pending.dayId,
                attemptId: pending.attemptId,
                senderClientId: pending.clientId
            )
        }
    }

    public func signOut() {
        persist()
        let attemptId = engine.attempt?.id ?? ""
        generation += 1
        signedIn = false
        clientId = ""
        engine = SessionEngine()
        programs = []
        history = []
        boxing = nil
        clearExerciseTimer()
        sync.isolateForSignOut()
        vault.clearActiveClientMarker()
        health.discard(attemptId: attemptId)
        statusMessage = nil
        syncStatus = .savedLocally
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
        clearExerciseTimer()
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
        if engine.phase == .active || engine.phase == .paused || engine.phase == .finishing {
            sync.rememberPendingStart(PendingStart(
                programId: programId,
                dayId: dayId,
                attemptId: attemptId,
                clientId: senderClientId,
                generation: generation
            ))
            return
        }
        start(program: program, day: day, attemptId: attemptId)
    }

    public func applyLibrary(_ library: ExerciseLibrary) {
        guard !library.isEmpty else { return }
        self.library = library
        vault.saveLibrary(library)
        programs = library.applying(to: programs)
        persistPrograms()
        engine.applyLibrary(library)
    }

    public func applyPrograms(_ programs: [SavedProgram], history: [WorkoutLogEntry]) {
        self.programs = library.applying(to: programs)
        self.history = history
        persistPrograms()
        engine.applyLibrary(library)
        let workoutOpen = engine.phase == .active || engine.phase == .paused || engine.phase == .finishing
        if !workoutOpen, let pending = sync.takePendingStart(clientId: clientId, generation: generation) {
            applyRemoteStart(
                programId: pending.programId,
                dayId: pending.dayId,
                attemptId: pending.attemptId,
                senderClientId: pending.clientId
            )
        }
    }

    public func persistPrograms() {
        vault.savePrograms(programs, history: history, clientId: clientId)
    }

    public func persist() {
        guard !clientId.isEmpty else { return }
        sync.bind(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "", restored: sync.queue)
        var snap = engine.snapshot()
        snap.boxing = boxing
        snap.exerciseTimerSeconds = exerciseTimerSeconds
        snap.exerciseTimerRunning = exerciseTimerRunning
        snap.exerciseTimerEndsAt = exerciseTimerEndsAt
        vault.saveSnapshot(snap, clientId: clientId)
        sync.persistSnapshot(snap)
        sync.queue.clientId = clientId
        let rejected = sync.queue.deadLetters.compactMap(\.op)
        engine.dropRejected(rejected)
        engine.dropAcknowledged(against: sync.queue)
        // While a flush is in flight the coordinator owns acknowledgements.
        // Absorbing engine ops here would resurrect ops the flush already sent.
        if !flushInFlight {
            sync.queue.absorbEngine(engine.pendingOps, issued: engine.issuedRevision, highWater: engine.revisionHighWater)
        }
        vault.saveOutbox(sync.queue)
        vault.savePrograms(programs, history: history, clientId: clientId)
        vault.savePrefs(engine.prefs, clientId: clientId)
    }

    public func restore() {
        guard !clientId.isEmpty else { return }
        library = vault.loadLibrary()
        programs = library.applying(to: vault.loadPrograms(clientId: clientId))
        history = vault.loadHistory(clientId: clientId)
        if let prefs = vault.loadPrefs(clientId: clientId) {
            engine.prefs = prefs
        }
        if let snap = vault.loadSnapshot(clientId: clientId), snap.clientId == clientId, snap.phase != .idle {
            engine.restore(snap)
            restoreTimers(from: snap)
            engine.applyLibrary(library)
        }
        sync.queue = vault.loadOutbox(clientId: clientId)
        engine.dropRejected(sync.queue.deadLetters.compactMap(\.op))
        engine.dropAcknowledged(against: sync.queue)
        sync.bind(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "", restored: sync.queue)
        refreshStatus()
    }

    public func restoreLocal() {
        guard token() != nil else { return }
        sync.restore(vault: vault, generation: generation)
        clientId = sync.account.clientId
        guard !clientId.isEmpty else { return }
        signedIn = true
        restore()
        if engine.phase == .idle, let snap = sync.snapshot, snap.clientId == clientId, snap.phase != .idle {
            engine.restore(snap)
            restoreTimers(from: snap)
            engine.applyLibrary(library)
        }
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
        if let day = engine.day, let program = engine.program, let attempt = engine.attempt?.id, !attempt.isEmpty {
            if let canonical = try? await backend.startAttempt(
                clientId: clientId, date: engine.logDate, dayId: day.id, programId: program.id, attemptId: attempt, accessToken: access
            ), !canonical.isEmpty, canonical != attempt {
                engine.adoptCanonicalAttempt(canonical)
                sync.queue.adoptAttempt(canonical)
                backend.rememberAttempt(canonical)
            }
        }
        flushInFlight = true
        var report = await sync.flush(accessToken: access, backend: backend, includeAttempt: true)
        guard generation == startedGeneration, clientId == startedClient else {
            flushInFlight = false
            return report
        }
        let currentAttempt = engine.attempt?.id ?? ""
        let aliased = !startedAttempt.isEmpty && currentAttempt != startedAttempt
            && report.sentOps.allSatisfy { $0.attemptId == currentAttempt || $0.attemptId == startedAttempt }
        if startedAttempt.isEmpty || currentAttempt == startedAttempt || aliased {
            engine.markSynced(sent: report.sentOps)
            engine.dropRejected(sync.queue.deadLetters.compactMap(\.op))
            engine.dropAcknowledged(against: sync.queue)
            for sent in report.sentRows {
                if let row = sent.row {
                    let canonical = WatchSyncRequests.canonicalAttemptId(row)
                    if !canonical.isEmpty, canonical != engine.attempt?.id {
                        engine.adoptCanonicalAttempt(canonical)
                        sync.queue.adoptAttempt(canonical)
                        backend.rememberAttempt(canonical)
                    }
                    applyStoredRow(row, submitted: sent.op)
                }
            }
        }
        if report.unauthorized {
            syncStatus = .actionRequired
            statusMessage = "Reconnect iPhone"
        } else {
            statusMessage = sync.queue.deadLetters.isEmpty ? nil : "Couldn't save"
            refreshStatus()
        }
        flushInFlight = false
        persist()
        if flushDepth < 8, !report.stoppedForRetry, !sync.queue.ops.isEmpty || !sync.queue.finishes.isEmpty {
            flushDepth += 1
            defer { flushDepth -= 1 }
            let next = await flush()
            report.merge(next)
            return report
        }
        return report
    }

    /// Drain work that arrived while a flush was in flight, without restarting
    /// the same pending snapshot forever.
    @discardableResult
    public func flushUntilIdle(limit: Int = 8) async -> FlushReport {
        var last = FlushReport()
        for _ in 0..<limit {
            last = await flush()
            if last.stoppedForRetry { return last }
            if sync.queue.ops.isEmpty && sync.queue.finishes.isEmpty { return last }
        }
        return last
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
        engine.applyAuthoritative(row: parsed, exerciseId: exerciseId, submitted: submitted, applied: parsed.applied)
    }

    public func refreshStatus() {
        sync.refreshStatus(
            pendingEngineOps: !engine.pendingOps.isEmpty,
            capabilityOn: capabilityOn(),
            unauthorized: false
        )
        syncStatus = sync.syncStatus
        if syncStatus == .heldChanges {
            statusMessage = "Couldn't save"
        } else if syncStatus != .actionRequired {
            statusMessage = nil
        }
    }

    public func retryDeadLetters() {
        let letters = sync.queue.deadLetters
        sync.queue.deadLetters.removeAll()
        for letter in letters {
            if let op = letter.op {
                let newerQueued = sync.queue.ops.contains { existing in
                    WorkoutRules.fieldKey(existing) == WorkoutRules.fieldKey(op)
                        && (existing.at > op.at || existing.revision > op.revision)
                }
                if newerQueued { continue }
                var fresh = op
                fresh.opId = UUID().uuidString
                fresh.revision = 0
                sync.queue.enqueue(fresh)
            }
            if let finish = letter.finish {
                sync.queue.enqueueFinish(finish)
            }
        }
        persist()
        refreshStatus()
    }

    public func dismissDeadLetters() {
        sync.queue.deadLetters.removeAll()
        persist()
        refreshStatus()
    }

    public func leaveSummary() {
        engine = SessionEngine()
        persist()
    }

    public func discardWorkout() async {
        let attempt = engine.attempt?.id ?? ""
        if let access = token(), !attempt.isEmpty {
            try? await backend.endAttempt(attemptId: attempt, accessToken: access)
        }
        health.discard(attemptId: attempt)
        boxing = nil
        clearExerciseTimer()
        engine = SessionEngine()
        persist()
    }

    @discardableResult
    public func finishAfterReconcile(early: Bool, heartRate: Int?, calories: Int?) async -> WorkoutLogEntry? {
        let started = WatchAccount(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "")
        await pullLiveSets()
        let current = WatchAccount(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "")
        guard WatchSyncCoordinator.acceptAsyncResult(started: started, current: current) else { return nil }
        guard let entry = engine.finish(early: early, heartRate: heartRate, calories: calories) else { return nil }
        history.removeAll { $0.id == entry.id }
        history.insert(entry, at: 0)
        persistPrograms()
        health.end(attemptId: engine.attempt?.id ?? "")
        sync.bind(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "", restored: sync.queue)
        engine.dropRejected(sync.queue.deadLetters.compactMap(\.op))
        sync.enqueuePending(engine.pendingOps)
        sync.enqueueFinish(entry)
        persist()
        return entry
    }

    public func applyRemoteFinish(attemptId: String, senderClientId: String, heartRate: Int?, calories: Int?) {
        guard WatchSyncCoordinator.acceptMessage(senderClientId: senderClientId, currentClientId: clientId) else { return }
        guard engine.attempt?.id == attemptId else { return }
        guard engine.phase == .active || engine.phase == .paused || engine.phase == .finishing else { return }
        if let entry = engine.finish(early: true, heartRate: heartRate, calories: calories) {
            sync.bind(clientId: clientId, generation: generation, attemptId: attemptId, restored: sync.queue)
            engine.dropRejected(sync.queue.deadLetters.compactMap(\.op))
            sync.enqueuePending(engine.pendingOps)
            sync.enqueueFinish(entry)
            history.removeAll { $0.id == entry.id }
            history.insert(entry, at: 0)
            persistPrograms()
        }
        health.end(attemptId: attemptId)
        persist()
    }

    public func pullLiveSets(jump: Bool = false, editingField: String? = nil) async {
        guard let access = token(),
              let day = engine.day,
              let program = engine.program,
              !clientId.isEmpty else { return }
        let started = WatchAccount(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "")
        if let access = token(), capabilityOn(), let day = engine.day {
            _ = try? await backend.openAttempt(clientId: clientId, date: engine.logDate, dayId: day.id, accessToken: access)
            // A pinned attempt changes only through alias adoption on the upsert response.
        }
        backend.rememberAttempt(engine.attempt?.id ?? "")
        do {
            let rows = try await backend.loadLiveSets(
                clientId: clientId,
                dayId: day.id,
                programId: program.id,
                date: engine.logDate,
                accessToken: access
            )
            let current = WatchAccount(clientId: clientId, generation: generation, attemptId: engine.attempt?.id ?? "")
            guard WatchSyncCoordinator.acceptAsyncResult(started: started, current: current) else { return }
            for raw in rows {
                guard let row = LiveSetRow.parse(raw) else { continue }
                if LiveReconcile.shouldApplyRemoteFinish(row: row, currentAttemptId: engine.attempt?.id),
                   engine.phase == .active {
                    applyRemoteFinish(attemptId: engine.attempt?.id ?? "", senderClientId: clientId, heartRate: nil, calories: nil)
                    return
                }
                if !LiveReconcile.belongsToAttempt(row, attemptId: engine.attempt?.id, migrationApplied: capabilityOn()) {
                    continue
                }
                let exerciseId = engine.exercises.first(where: {
                    $0.id == row.exerciseName || $0.exerciseId == row.exerciseName || $0.name == row.exerciseName
                })?.id ?? row.exerciseName
                if editingField == nil || engine.setNum != row.setNum || engine.currentExercise?.id != exerciseId {
                    LiveReconcile.apply(row: row, to: engine, exerciseId: exerciseId)
                }
            }
            if jump { engine.jumpToFirstUnfinished() }
            persist()
        } catch {
            syncStatus = engine.pendingOps.isEmpty ? syncStatus : .pendingSync
        }
    }

    public func startBoxingTimer(now: Date? = nil) {
        guard var session = boxing else { return }
        session.start(now: now ?? self.now())
        boxing = session
        persist()
    }

    public func tickBoxing(now: Date? = nil) {
        guard var session = boxing, session.running else { return }
        let before = session.finishedRounds
        session.tick(now: now ?? self.now())
        boxing = session
        if session.finishedRounds > before {
            recordBoxingProgress()
            persist()
        }
    }

    public func skipBoxingPhase() {
        guard var session = boxing else { return }
        if session.phase == "break" {
            session.skipBreak(now: now())
        } else {
            session.skipWorkWithoutCounting(now: now())
        }
        boxing = session
        persist()
    }

    public func completeBoxingRound() {
        guard var session = boxing else { return }
        if session.phase == "done" { return }
        let before = session.finishedRounds
        session.completeCurrentRound(now: now())
        boxing = session
        if session.finishedRounds > before {
            recordBoxingProgress()
        }
        persist()
    }

    @discardableResult
    public func finishBoxingDay() -> Bool {
        guard let session = boxing, session.finishedRounds > 0 else { return false }
        recordBoxingProgress()
        let logged = engine.logSet()
        persist()
        return logged
    }

    public func startExerciseTimer(now: Date? = nil) {
        let prescribed = WorkoutRules.parseRestSeconds(engine.currentExercise?.time) ?? 40
        let started = now ?? self.now()
        exerciseTimerSeconds = prescribed
        exerciseTimerRunning = true
        exerciseTimerEndsAt = started.addingTimeInterval(TimeInterval(prescribed))
        persist()
    }

    public func tickExerciseTimer(now: Date? = nil) {
        guard exerciseTimerRunning, let ends = exerciseTimerEndsAt else { return }
        let left = max(0, Int(ceil(ends.timeIntervalSince(now ?? self.now()))))
        exerciseTimerSeconds = left
        if left <= 0 {
            exerciseTimerRunning = false
            exerciseTimerEndsAt = nil
        }
    }

    public func stopExerciseTimer(writeElapsed: Bool = true) {
        if exerciseTimerRunning, let ends = exerciseTimerEndsAt {
            exerciseTimerSeconds = max(0, Int(ceil(ends.timeIntervalSince(now()))))
        }
        exerciseTimerRunning = false
        exerciseTimerEndsAt = nil
        let prescribed = WorkoutRules.parseRestSeconds(engine.currentExercise?.time) ?? 40
        if writeElapsed, let remaining = exerciseTimerSeconds {
            let elapsed = TimedSetClock.elapsedSeconds(prescribed: prescribed, remaining: remaining)
            engine.editTime(WorkoutRules.formatRestClock(elapsed))
        }
        persist()
    }

    public func clearExerciseTimer() {
        exerciseTimerSeconds = nil
        exerciseTimerRunning = false
        exerciseTimerEndsAt = nil
    }

    public func pauseTimers() {
        boxing?.pauseClock(now: now())
        if exerciseTimerRunning, let ends = exerciseTimerEndsAt {
            exerciseTimerSeconds = max(0, Int(ceil(ends.timeIntervalSince(now()))))
            exerciseTimerRunning = false
        }
    }

    public func resumeTimers() {
        boxing?.resumeClock(now: now())
        if let left = exerciseTimerSeconds, left > 0, engine.phase == .active {
            exerciseTimerRunning = true
            exerciseTimerEndsAt = now().addingTimeInterval(TimeInterval(left))
        }
    }

    private func recordBoxingProgress() {
        guard var session = boxing, let exercise = engine.currentExercise else { return }
        let already = session.roundsByExercise[exercise.id] ?? 0
        if session.finishedRounds > already {
            for _ in already..<session.finishedRounds {
                session.addRound(to: exercise.id)
            }
        }
        boxing = session
        engine.recordBoxingRounds(
            exerciseId: exercise.id,
            rounds: session.finishedRounds,
            planned: exercise.rounds ?? session.clock.totalRounds
        )
    }

    private func restoreTimers(from snap: SessionSnapshot) {
        boxing = snap.boxing
        boxing?.tick(now: now())
        exerciseTimerSeconds = snap.exerciseTimerSeconds
        exerciseTimerRunning = snap.exerciseTimerRunning
        exerciseTimerEndsAt = snap.exerciseTimerEndsAt
        if exerciseTimerRunning, let ends = exerciseTimerEndsAt {
            exerciseTimerSeconds = max(0, Int(ceil(ends.timeIntervalSince(now()))))
            if exerciseTimerSeconds == 0 {
                exerciseTimerRunning = false
                exerciseTimerEndsAt = nil
            }
        }
    }
}
