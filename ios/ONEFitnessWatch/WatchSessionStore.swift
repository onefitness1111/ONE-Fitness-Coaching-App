import Foundation
import HealthKit
import Network
import SwiftUI
import WatchKit

final class UserDefaultsStorage: WatchStorage {
    func data(forKey key: String) -> Data? { UserDefaults.standard.data(forKey: key) }
    func set(_ data: Data?, forKey key: String) {
        if let data { UserDefaults.standard.set(data, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }
    func string(forKey key: String) -> String? { UserDefaults.standard.string(forKey: key) }
    func set(_ value: String?, forKey key: String) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }
    func remove(forKey key: String) { UserDefaults.standard.removeObject(forKey: key) }
}

@MainActor
final class WatchSessionStore: ObservableObject {
    static weak var sharedForLaunch: WatchSessionStore?
    @Published var engine = SessionEngine()
    @Published var programs: [SavedProgram] = []
    @Published var history: [WorkoutLogEntry] = []
    @Published var signedIn = false
    @Published var clientId = ""
    @Published var syncStatus: SyncStatus = .savedLocally
    @Published var heartRate: Int?
    @Published var averageHeartRate: Int?
    @Published var calories: Int?
    @Published var showMetrics = false
    @Published var editingField: String?
    @Published var crownValue: Double = 0
    @Published var screenshotScene: String?
    @Published var sampleData = false
    @Published var testAccountData = false
    @Published var fixtureFirstName = ""
    @Published var chooseDay = false
    @Published var statusMessage: String?
    @Published var showHelp = false
    @Published var tips = TipDirector()
    @Published var exerciseTimerSeconds: Int?
    @Published var exerciseTimerRunning = false
    private var exerciseTimerEndsAt: Date?
    @Published var boxingRound = 1
    @Published var boxingSecondsLeft: Int?
    @Published var boxingPhase: String = "idle"
    @Published var boxingTimerRunning = false
    @Published var offline = false
    @Published var handoffFromPhone = false
    private let sync = WatchSyncCoordinator()
    private var outbox: OutboxQueue {
        get { sync.queue }
        set { sync.queue = newValue }
    }
    private var pendingStart: PendingStart? {
        get { sync.pendingStart }
        set { sync.pendingStart = newValue }
    }
    private var livePoll: Timer?
    private let vault = AccountVault(storage: UserDefaultsStorage())
    private var authGeneration = 0
    private var pathMonitor: NWPathMonitor?
    private var boxingSession: BoxingSession?
    var logSetHint: String?

    private var timer: Timer?
    private let snapshotKey = "onefitness.watch.session.v1"
    private let programKey = "onefitness.watch.programs.v1"
    private let tipKey = "onefitness.watch.tips.v1"

    var hasActiveWorkout: Bool {
        engine.attempt != nil && engine.day != nil && engine.phase != .summary
    }

    var showingWorkout: Bool {
        engine.phase == .active || engine.phase == .paused || engine.phase == .finishing
    }

    func handleWatchAppStart(_ configuration: HKWorkoutConfiguration) {
        HealthWorkoutController.shared.start(
            attemptId: engine.attempt?.id ?? "",
            activityType: configuration.activityType
        )
    }

    func bootstrap() {
        Self.sharedForLaunch = self
        sync.vault = vault
        applyLaunchArguments()
        restoreTips()
        if screenshotScene == nil {
            restoreLocal()
        }
        WatchConnectivityBridge.shared.store = self
        WatchConnectivityBridge.shared.activate()
        HealthWorkoutController.shared.store = self
        HealthWorkoutController.shared.recoverActiveWorkoutSession()
        startPathMonitor()
        if testAccountData {
            loadFixture()
            applyScreenshotScene()
        } else if sampleData {
            loadSample()
            applyScreenshotScene()
        } else {
            Task { await refreshFromBackendIfPossible() }
        }
        startClock()
        refreshTips()
    }

    var bannerLabel: String? {
        if testAccountData { return "Test account data" }
        if sampleData { return "SAMPLE DATA" }
        return nil
    }

    var screenshotProgram: SavedProgram {
        programs.first(where: { $0.status == "active" }) ?? programs.first ?? SampleData.program
    }

    var screenshotDay: ProgramDay {
        if testAccountData, let seedDay = fixtureNextDay { return seedDay }
        return screenshotProgram.programDays.first { !$0.suggested } ?? SampleData.pushDay
    }

    private var fixtureNextDay: ProgramDay?

    func loadSample() {
        sampleData = true
        signedIn = true
        clientId = SampleData.clientId
        programs = [SampleData.program]
        history = [SampleData.lastPush]
        persistPrograms()
    }

    func loadFixture() {
        testAccountData = true
        signedIn = true
        let urls = [
            FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("test-account-program.json"),
            Bundle.main.url(forResource: "test-account-program", withExtension: "json"),
        ].compactMap { $0 }
        for url in urls {
            guard let data = try? Data(contentsOf: url), let seed = try? FixtureSeed.parse(data) else { continue }
            fixtureFirstName = seed.firstName
            clientId = seed.clientId
            programs = seed.programs
            history = seed.history
            fixtureNextDay = seed.nextDay()
            persistPrograms()
            return
        }
        // Fixture missing: keep the pipeline alive with invented sample data.
        loadSample()
        testAccountData = false
    }

    func startNextWorkout() {
        guard let program = CycleLogic.activeProgram(in: programs),
              let day = CycleLogic.nextCommittedDay(program: program, logs: history) else {
            statusMessage = "No workout day is ready."
            return
        }
        start(program: program, day: day)
    }

    func start(program: SavedProgram, day: ProgramDay) {
        guard program.status == "active" else {
            statusMessage = "That program is not active."
            return
        }
        let attempt = WorkoutAttempt(
            id: UUID().uuidString,
            clientId: clientId,
            programId: program.id,
            dayId: day.id
        )
        if let clock = day.boxing {
            boxingSession = BoxingSession(clock: clock)
            boxingRound = 1
            boxingSecondsLeft = clock.roundSeconds
            boxingPhase = "idle"
            boxingTimerRunning = false
        } else {
            boxingSession = nil
        }
        engine.start(program: program, day: day, attempt: attempt, history: history, clientId: clientId)
        handoffFromPhone = false
        persist()
        WatchConnectivityBridge.shared.sendSession()
        startLivePoll()
        HealthWorkoutController.shared.start(
            attemptId: attempt.id,
            activityType: day.boxing != nil ? .boxing : .traditionalStrengthTraining
        )
        haptic(.click)
        objectWillChange.send()
        refreshTips()
    }

    func resume() {
        engine.resumeExisting()
        persist()
        haptic(.click)
        objectWillChange.send()
    }

    func logSet() {
        commitCrownPreview()
        if engine.currentExercise.map(WorkoutRules.logKind) == .timed {
            if exerciseTimerRunning {
                stopExerciseTimer(writeElapsed: parseSeconds(engine.currentDraft().time) == nil)
            }
            let prescribed = WorkoutRules.parseRestSeconds(engine.currentExercise?.time) ?? 40
            let draftSeconds = parseSeconds(engine.currentDraft().time)
            guard let elapsed = TimedSetClock.loggedSeconds(
                prescribed: prescribed,
                remaining: exerciseTimerSeconds,
                draftSeconds: draftSeconds,
                timerRunning: false,
                timerStarted: exerciseTimerSeconds != nil
            ) else {
                logSetHint = "Start the timer, stop it, or edit the time, then tap Log Set."
                haptic(.retry)
                objectWillChange.send()
                return
            }
            engine.editTime(WorkoutRules.formatRestClock(elapsed))
        }
        if engine.logSet() {
            exerciseTimerSeconds = nil
            exerciseTimerRunning = false
            exerciseTimerEndsAt = nil
            logSetHint = nil
            haptic(.success)
            persist()
            flushOutbox()
            WatchConnectivityBridge.shared.sendSession()
            objectWillChange.send()
            refreshTips()
            startLivePoll()
        } else {
            logSetHint = unavailableLogReason()
            haptic(.retry)
            objectWillChange.send()
        }
    }

    func undo() {
        engine.undoLastSet()
        persist()
        flushOutbox()
        haptic(.click)
        objectWillChange.send()
    }

    func skipRest() {
        engine.skipRest()
        persist()
        haptic(.click)
        objectWillChange.send()
    }

    func requestFinish() {
        engine.requestFinish()
        objectWillChange.send()
    }

    func leaveSummary() {
        // The finish stays in the account outbox. The engine can leave summary.
        engine = SessionEngine()
        showMetrics = false
        persist()
        objectWillChange.send()
        flushOutbox()
    }

    func cancelFinish() {
        engine.cancelFinish()
        objectWillChange.send()
    }

    func pause() {
        engine.pause()
        boxingSession?.pauseClock()
        if exerciseTimerRunning, let ends = exerciseTimerEndsAt {
            exerciseTimerSeconds = max(0, Int(ceil(ends.timeIntervalSinceNow)))
            exerciseTimerRunning = false
        }
        HealthWorkoutController.shared.pause()
        persist()
        haptic(.click)
    }

    func resumeFromPause() {
        engine.resume()
        boxingSession?.resumeClock()
        if let left = exerciseTimerSeconds, left > 0, engine.phase == .active {
            exerciseTimerRunning = true
            exerciseTimerEndsAt = Date().addingTimeInterval(TimeInterval(left))
        }
        HealthWorkoutController.shared.resume()
        persist()
        haptic(.click)
    }

    func confirmFinish(early: Bool) {
        Task { await finishAfterReconcile(early: early) }
    }

    private func finishAfterReconcile(early: Bool) async {
        let started = WatchAccount(clientId: clientId, generation: authGeneration, attemptId: engine.attempt?.id ?? "")
        await pullLiveSets()
        guard WatchSyncCoordinator.acceptAsyncResult(
            started: started,
            current: WatchAccount(clientId: clientId, generation: authGeneration, attemptId: engine.attempt?.id ?? "")
        ) else { return }
        if let entry = engine.finish(early: early, heartRate: heartRate, calories: calories) {
            history.removeAll { $0.id == entry.id }
            history.insert(entry, at: 0)
            persistPrograms()
            HealthWorkoutController.shared.end(attemptId: engine.attempt?.id ?? "")
            sync.bind(clientId: clientId, generation: authGeneration, attemptId: engine.attempt?.id ?? "", restored: outbox)
            sync.enqueuePending(engine.pendingOps)
            sync.enqueueFinish(entry)
            persist()
            flushOutbox()
            haptic(.success)
        }
    }

    func beginEdit(_ field: String) {
        commitCrownPreview()
        editingField = field
        let draft = engine.currentDraft()
        switch field {
        case "reps":
            crownValue = Double(draft.reps ?? engine.placeholderReps() ?? 0)
        case "weight":
            let canonical = draft.weightLbs ?? engine.placeholderWeightLbs() ?? 0
            crownValue = WorkoutRules.canonicalLbsToEntered(
                totalLbs: canonical,
                prefs: engine.prefs,
                kind: currentLoadKind()
            )
        case "time":
            crownValue = Double(parseSeconds(draft.time) ?? 0)
        case "distance":
            crownValue = parseDistance(draft.distance) ?? 0
        default:
            crownValue = 0
        }
        haptic(.click)
        refreshTips()
    }

    func applyCrown() {
        guard let field = editingField else { return }
        switch field {
        case "reps":
            engine.editReps(max(0, Int(crownValue.rounded())))
        case "weight":
            let kind = currentLoadKind()
            let canonical = WorkoutRules.enteredToCanonicalLbs(
                entered: crownValue,
                prefs: engine.prefs,
                kind: kind
            )
            engine.editWeightLbs(canonical)
        case "time":
            if exerciseTimerRunning { stopExerciseTimer(writeElapsed: false) }
            engine.editTime(WorkoutRules.formatRestClock(Int(crownValue.rounded())))
        case "distance":
            engine.editDistance(String(format: "%.0f m", crownValue))
        default:
            break
        }
        persist()
    }

    func endEdit() {
        applyCrown()
        editingField = nil
        haptic(.click)
        refreshTips()
    }

    func recall(_ field: String) {
        if engine.recall(field: field) {
            haptic(.click)
            persist()
        }
    }

    func swipe(_ delta: Int) {
        engine.swipeBy(delta)
        persist()
        haptic(.click)
        refreshTips()
    }

    func tick() {
        engine.tick()
        if engine.restRemaining == 0 && engine.restTotal != nil && !engine.restRunning {
            haptic(.notification)
            engine.skipRest()
        }
        if exerciseTimerRunning, let ends = exerciseTimerEndsAt {
            let left = max(0, Int(ceil(ends.timeIntervalSinceNow)))
            exerciseTimerSeconds = left
            if left <= 0 {
                exerciseTimerRunning = false
                exerciseTimerEndsAt = nil
            }
        }
        tickBoxing()
        objectWillChange.send()
    }

    func skipBoxingPhase() {
        guard var session = boxingSession else { return }
        if session.phase == "break" {
            session.skipBreak()
        } else {
            session.skipWorkWithoutCounting()
        }
        boxingSession = session
        syncBoxingPublished()
        objectWillChange.send()
    }

    func logBoxingRounds() {
        completeBoxingRound()
    }

    func finishBoxingDay() {
        guard let session = boxingSession, session.finishedRounds > 0 else {
            logSetHint = "Finish a round, then log it."
            objectWillChange.send()
            return
        }
        recordBoxingProgress(session)
        _ = engine.logSet()
        persist()
        flushOutbox()
        objectWillChange.send()
    }

    func completeBoxingRound() {
        guard var session = boxingSession else { return }
        if session.phase == "done" { return }
        let before = session.finishedRounds
        session.completeCurrentRound()
        if session.finishedRounds > before {
            recordBoxingProgress(session)
            session = boxingSession ?? session
        }
        boxingSession = session
        syncBoxingPublished()
        persist()
        haptic(.success)
        objectWillChange.send()
    }

    func startBoxingTimer() {
        guard var session = boxingSession else { return }
        session.start()
        boxingSession = session
        syncBoxingPublished()
        haptic(.click)
        objectWillChange.send()
    }

    private func tickBoxing() {
        guard var session = boxingSession, session.running else { return }
        let before = session.finishedRounds
        session.tick()
        if session.finishedRounds > before {
            recordBoxingProgress(session)
            session = boxingSession ?? session
        }
        boxingSession = session
        syncBoxingPublished()
        if session.phase == "done" { haptic(.notification) }
    }

    private func recordBoxingProgress(_ session: BoxingSession) {
        guard let exercise = engine.currentExercise else { return }
        var next = session
        next.addRound(to: exercise.id)
        boxingSession = next
        engine.recordBoxingRounds(
            exerciseId: exercise.id,
            rounds: next.finishedRounds,
            planned: exercise.rounds ?? next.clock.totalRounds
        )
    }

    private func syncBoxingPublished() {
        boxingRound = boxingSession?.round ?? 1
        boxingSecondsLeft = boxingSession?.secondsLeft
        boxingPhase = boxingSession?.phase ?? "idle"
        boxingTimerRunning = boxingSession?.running ?? false
    }

    func startExerciseTimer() {
        let prescribed = WorkoutRules.parseRestSeconds(engine.currentExercise?.time) ?? 40
        exerciseTimerSeconds = prescribed
        exerciseTimerRunning = true
        exerciseTimerEndsAt = Date().addingTimeInterval(TimeInterval(prescribed))
        haptic(.click)
        objectWillChange.send()
    }

    func stopExerciseTimer(writeElapsed: Bool = true) {
        if exerciseTimerRunning, let ends = exerciseTimerEndsAt {
            exerciseTimerSeconds = max(0, Int(ceil(ends.timeIntervalSinceNow)))
        }
        exerciseTimerRunning = false
        exerciseTimerEndsAt = nil
        let prescribed = WorkoutRules.parseRestSeconds(engine.currentExercise?.time) ?? 40
        if writeElapsed, let remaining = exerciseTimerSeconds {
            let elapsed = TimedSetClock.elapsedSeconds(prescribed: prescribed, remaining: remaining)
            engine.editTime(WorkoutRules.formatRestClock(elapsed))
        }
        haptic(.click)
        objectWillChange.send()
    }

    func refreshTips() {
        if screenshotScene?.hasPrefix("tip-") == true { return }
        if screenshotScene != nil && screenshotScene?.hasPrefix("tip-") != true {
            return
        }
        tips.consider(currentMoment())
        objectWillChange.send()
    }

    func dismissTip() {
        tips.dismissCurrent()
        persistTips()
        haptic(.click)
        refreshTips()
    }

    func dismissHint() {
        tips.dismissHint()
        persistTips()
        haptic(.click)
        refreshTips()
    }

    func skipAllTips() {
        tips.skipAllTips()
        persistTips()
        haptic(.click)
        objectWillChange.send()
    }

    func replayTip(_ tip: WatchTip) {
        showHelp = false
        tips.replay(tip)
        haptic(.click)
        objectWillChange.send()
    }

    func resetTips() {
        tips.resetAll()
        persistTips()
        refreshTips()
    }

    func currentMoment() -> TipMoment {
        let exercise = engine.currentExercise
        let kind = exercise.map(WorkoutRules.logKind)
        let draft = engine.currentDraft()
        let valid: Bool = {
            guard let kind else { return false }
            return WorkoutRules.setIsValidCompletion(
                kind: kind,
                reps: draft.reps,
                weight: draft.weightLbs,
                time: draft.time,
                distance: draft.distance,
                roundsCompleted: boxingRound
            )
        }()
        let historyRecall = exercise.flatMap {
            WorkoutRules.previousPerformance(
                logs: history,
                exercise: $0,
                setNum: 1,
                dayId: engine.day?.id
            )
        } != nil
        let previousRecall = (exercise != nil && engine.setNum > 1)
            ? (engine.logged[exercise!.id]?[engine.setNum - 1]?.completed == true)
            : false
        let screen: String = {
            if showHelp { return "help" }
            if engine.phase == .summary { return "summary" }
            if engine.phase == .finishing { return "finish" }
            if engine.phase == .paused { return "pause" }
            if showMetrics { return "metrics" }
            if showingWorkout { return "exercise" }
            if chooseDay { return "choose" }
            return "home"
        }()
        return TipMoment(
            screen: screen,
            hasActiveWorkout: hasActiveWorkout,
            editingField: editingField,
            setNum: engine.setNum,
            prescribedSets: exercise?.prescribedSets ?? 3,
            hasHistoryRecall: historyRecall,
            hasPreviousSetRecall: previousRecall,
            draftLooksValid: valid,
            restRunning: engine.restRunning,
            isSuperset: engine.supersetLabel != nil,
            isUnilateral: exercise?.isUnilateral == true,
            logKind: kind,
            hasDistance: !(exercise?.distance ?? "").isEmpty,
            canUndo: engine.lastUndo != nil,
            hasCompletedSet: exercise.flatMap { engine.logged[$0.id]?.values.contains(where: \.completed) } ?? false,
            justFinishedWorkout: engine.phase == .summary,
            offline: offline,
            syncStatus: syncStatus,
            timedExerciseRunning: exerciseTimerRunning,
            boxingTimerRunning: boxingTimerRunning
        )
    }

    private func persistTips() {
        let memory = TipMemory(dismissed: tips.dismissed.map(\.rawValue), skipAll: tips.skipAll)
        if let data = try? JSONEncoder().encode(memory) {
            UserDefaults.standard.set(data, forKey: tipKey)
        }
    }

    private func restoreTips() {
        guard let data = UserDefaults.standard.data(forKey: tipKey),
              let memory = try? JSONDecoder().decode(TipMemory.self, from: data) else { return }
        tips = TipDirector(
            dismissed: Set(memory.dismissed.compactMap(WatchTip.init(rawValue:))),
            skipAll: memory.skipAll
        )
    }

    private var previewReturnIndex: Int?

    func previewSupersetPartner(_ preview: Bool) {
        engine.setCrownPreview(preview)
        objectWillChange.send()
    }

    func commitCrownPreview() {
        previewReturnIndex = nil
        engine.focusDisplayedExercise()
    }

    func applyRemoteStart(programId: String, dayId: String, attemptId: String, senderClientId: String) {
        guard WatchSyncCoordinator.acceptMessage(senderClientId: senderClientId, currentClientId: clientId) else { return }
        guard let program = programs.first(where: { $0.id == programId }),
              let day = program.programDays.first(where: { $0.id == dayId }) else {
            sync.rememberPendingStart(PendingStart(
                programId: programId,
                dayId: dayId,
                attemptId: attemptId,
                clientId: senderClientId,
                generation: authGeneration
            ))
            return
        }
        if engine.attempt?.id == attemptId, engine.phase == .active || engine.phase == .paused { return }
        let attempt = WorkoutAttempt(id: attemptId, clientId: clientId, programId: programId, dayId: dayId)
        if let clock = day.boxing {
            boxingSession = BoxingSession(clock: clock)
            boxingRound = 1
            boxingSecondsLeft = clock.roundSeconds
            boxingPhase = "idle"
            boxingTimerRunning = false
        } else {
            boxingSession = nil
        }
        engine.start(program: program, day: day, attempt: attempt, history: history, clientId: clientId)
        handoffFromPhone = true
        persist()
        startLivePoll()
        HealthWorkoutController.shared.start(
            attemptId: attemptId,
            activityType: day.boxing != nil ? .boxing : .traditionalStrengthTraining
        )
        Task { await pullLiveSets(jump: true) }
    }

    func applyRemoteFinish(attemptId: String, senderClientId: String = "") {
        guard WatchSyncCoordinator.acceptMessage(senderClientId: senderClientId, currentClientId: clientId) else { return }
        guard engine.attempt?.id == attemptId else { return }
        guard engine.phase == .active || engine.phase == .paused || engine.phase == .finishing else { return }
        if let entry = engine.finish(early: true, heartRate: heartRate, calories: calories) {
            sync.bind(clientId: clientId, generation: authGeneration, attemptId: attemptId, restored: outbox)
            sync.enqueuePending(engine.pendingOps)
            sync.enqueueFinish(entry)
            history.removeAll { $0.id == entry.id }
            history.insert(entry, at: 0)
            persistPrograms()
        }
        HealthWorkoutController.shared.end(attemptId: attemptId)
        persist()
        flushOutbox()
        objectWillChange.send()
    }

    func applyAuth(clientId: String, accessToken: String, prefs: WeightLoggingPrefs? = nil) {
        guard WatchSyncCoordinator.acceptAuth(clientId: clientId, accessToken: accessToken, serverUserId: nil) else { return }
        let sameAccount = signedIn && self.clientId == clientId
        if !self.clientId.isEmpty, self.clientId != clientId {
            persist()
            persistPrograms()
            vault.saveOutbox(outbox)
            authGeneration += 1
            engine = SessionEngine()
            programs = []
            history = []
            outbox = OutboxQueue(clientId: clientId)
        }
        self.clientId = clientId
        signedIn = true
        if let prefs {
            engine.prefs = prefs
            vault.savePrefs(prefs, clientId: clientId)
        } else if let saved = vault.loadPrefs(clientId: clientId) {
            engine.prefs = saved
        }
        if !sameAccount {
            restoreAccountData()
        }
        KeychainStore.save(accessToken, account: "access")
        KeychainStore.delete(account: "refresh")
        vault.saveClientId(clientId)
        let generation = authGeneration
        Task {
            await refreshFromBackendIfPossible()
            guard self.authGeneration == generation, self.clientId == clientId else { return }
            if let pending = sync.takePendingStart(clientId: clientId, generation: authGeneration) {
                applyRemoteStart(programId: pending.programId, dayId: pending.dayId, attemptId: pending.attemptId, senderClientId: pending.clientId)
            }
            flushOutbox()
        }
    }

    func clearSession() {
        // Unsynced work stays on disk under this account. It is not uploaded
        // after sign-out, and another account cannot see it.
        persist()
        persistPrograms()
        vault.saveOutbox(outbox)
        authGeneration += 1
        KeychainStore.delete(account: "access")
        KeychainStore.delete(account: "refresh")
        signedIn = false
        clientId = ""
        programs = []
        history = []
        engine = SessionEngine()
        boxingSession = nil
        sync.isolateForSignOut()
        vault.clearActiveClientMarker()
        HealthWorkoutController.shared.end(attemptId: "")
        livePoll?.invalidate()
        objectWillChange.send()
    }

    func startLivePoll() {
        livePoll?.invalidate()
        livePoll = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.pullLiveSets()
            }
        }
        Task { await pullLiveSets() }
    }

    func pullLiveSets(jump: Bool = false) async {
        guard !sampleData, !testAccountData else { return }
        guard let token = KeychainStore.read(account: "access"),
              let day = engine.day,
              let program = engine.program,
              !clientId.isEmpty else { return }
        do {
            let started = WatchAccount(clientId: clientId, generation: authGeneration, attemptId: engine.attempt?.id ?? "")
            let rows = try await BackendClient.shared.loadLiveSets(
                clientId: clientId,
                dayId: day.id,
                programId: program.id,
                date: engine.logDate,
                accessToken: token
            )
            let current = WatchAccount(clientId: self.clientId, generation: authGeneration, attemptId: engine.attempt?.id ?? "")
            guard WatchSyncCoordinator.acceptAsyncResult(started: started, current: current) else { return }
            let editing = editingField
            for raw in rows {
                guard let row = LiveSetRow.parse(raw) else { continue }
                if LiveReconcile.shouldApplyRemoteFinish(row: row, currentAttemptId: engine.attempt?.id),
                   engine.phase == .active {
                    applyRemoteFinish(attemptId: engine.attempt?.id ?? "", senderClientId: clientId)
                    return
                }
                if !LiveReconcile.belongsToAttempt(
                    row,
                    attemptId: engine.attempt?.id,
                    migrationApplied: BackendClient.shared.migrationApplied
                ) {
                    continue
                }
                let exerciseId = engine.exercises.first(where: {
                    $0.id == row.exerciseName || $0.exerciseId == row.exerciseName || $0.name == row.exerciseName
                })?.id ?? row.exerciseName
                if editing == nil || engine.setNum != row.setNum || engine.currentExercise?.id != exerciseId {
                    LiveReconcile.apply(row: row, to: engine, exerciseId: exerciseId)
                }
            }
            if jump { engine.jumpToFirstUnfinished() }
            persist()
            objectWillChange.send()
        } catch {
            syncStatus = engine.pendingOps.isEmpty ? syncStatus : .pendingSync
        }
    }

    private static func parseDate(_ raw: Any?) -> Date? {
        guard let text = raw as? String else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    func refreshFromBackendIfPossible() async {
        guard !sampleData else { return }
        guard let token = KeychainStore.read(account: "access"), !clientId.isEmpty else { return }
        let startedGeneration = authGeneration
        let startedAccount = clientId
        do {
            let serverId: String
            do {
                serverId = try await BackendClient.shared.verifiedUserId(accessToken: token)
            } catch let failure as BackendFailure where failure.outcome == .unauthorized || failure.outcome == .forbidden {
                guard self.authGeneration == startedGeneration, self.clientId == startedAccount else { return }
                syncStatus = .pendingSync
                statusMessage = "Reconnect iPhone"
                return
            } catch {
                // Offline or a transient error keeps the local workout.
                syncStatus = engine.pendingOps.isEmpty ? .savedLocally : .pendingSync
                return
            }
            guard self.authGeneration == startedGeneration, self.clientId == startedAccount else { return }
            let check = WatchSyncCoordinator.identityResult(
                clientId: clientId,
                accessToken: token,
                serverUserId: serverId,
                transportFailed: false,
                authRejected: false
            )
            guard check == .accepted else {
                guard self.authGeneration == startedGeneration, self.clientId == startedAccount else { return }
                clearSession()
                return
            }
            let generation = authGeneration
            let account = clientId
            let payload = try await BackendClient.shared.loadClient(clientId: clientId, accessToken: token)
            guard self.authGeneration == generation, self.clientId == account else { return }
            programs = payload.programs
            history = payload.logs
            persistPrograms()
            sync.refreshStatus(
                pendingEngineOps: !engine.pendingOps.isEmpty,
                capabilityOn: BackendClient.shared.migrationApplied
            )
            syncStatus = sync.syncStatus
        } catch {
            syncStatus = engine.pendingOps.isEmpty ? .savedLocally : .pendingSync
        }
    }

    func flushOutbox() {
        sync.bind(clientId: clientId, generation: authGeneration, attemptId: engine.attempt?.id ?? "", restored: outbox)
        engine.dropRejected(outbox.deadLetters.compactMap(\.op))
        sync.enqueuePending(engine.pendingOps)
        guard !outbox.isEmpty else {
            syncStatus = engine.pendingOps.isEmpty ? .savedLocally : .pendingSync
            return
        }
        syncStatus = .pendingSync
        persist()
        Task {
            guard signedIn, let token = KeychainStore.read(account: "access") else { return }
            let generation = authGeneration
            let account = clientId
            let attempt = engine.attempt?.id ?? ""
            await BackendClient.shared.refreshCapability(accessToken: token, force: true)
            guard self.authGeneration == generation, self.clientId == account else { return }
            if !BackendClient.shared.migrationApplied {
                statusMessage = "Watch sync is not available yet."
                syncStatus = .pendingSync
                persist()
                objectWillChange.send()
                return
            }
            let report = await sync.flush(
                accessToken: token,
                backend: BackendClient.shared,
                includeAttempt: true
            )
            guard self.authGeneration == generation, self.clientId == account else { return }
            for id in report.sentFinishes {
                WatchConnectivityBridge.shared.sendFinish(attemptId: id)
            }
            if attempt.isEmpty || self.engine.attempt?.id == attempt {
                engine.markSynced(sent: report.sentOps)
                engine.dropRejected(report.sentOps.isEmpty ? outbox.deadLetters.compactMap(\.op) : outbox.deadLetters.compactMap(\.op))
                for row in report.storedRows {
                    guard let parsed = LiveSetRow.parse(row) else { continue }
                    let exerciseId = engine.exercises.first(where: {
                        $0.id == parsed.exerciseName || $0.exerciseId == parsed.exerciseName || $0.name == parsed.exerciseName
                    })?.id ?? parsed.exerciseName
                    LiveReconcile.apply(row: parsed, to: engine, exerciseId: exerciseId)
                }
            }
            if report.unauthorized {
                syncStatus = .actionRequired
                statusMessage = "Reconnect iPhone"
            } else {
                sync.refreshStatus(
                    pendingEngineOps: !engine.pendingOps.isEmpty,
                    capabilityOn: true,
                    unauthorized: false
                )
                syncStatus = sync.syncStatus
            }
            persist()
            objectWillChange.send()
            if !report.stoppedForRetry, !outbox.ops.isEmpty || !outbox.finishes.isEmpty {
                flushOutbox()
            }
        }
    }

    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                self.offline = path.status != .satisfied
                if path.status == .satisfied {
                    self.flushOutbox()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "onefitness.watch.path"))
        pathMonitor = monitor
    }

    private func unavailableLogReason() -> String {
        guard let exercise = engine.displayedExercise ?? engine.currentExercise else {
            return "Choose an exercise first."
        }
        let kind = WorkoutRules.logKind(exercise)
        switch kind {
        case .strength:
            return "Enter reps and weight, then log the set."
        case .bodyweight:
            return "Enter reps, then log the set."
        case .timed:
            return "Enter a time, then log the set."
        case .distance:
            return "Enter a distance, then log the set."
        case .boxing:
            return "Finish a round, then log it."
        }
    }

    private func currentLoadKind() -> LoadKind {
        guard let exercise = engine.currentExercise else { return .other }
        return WorkoutRules.loadKind(
            equipment: exercise.equipment,
            name: exercise.name,
            laterality: exercise.laterality
        )
    }

    private func startClock() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func scoped(_ base: String) -> String {
        let id = clientId.isEmpty ? (UserDefaults.standard.string(forKey: "onefitness.watch.client") ?? "") : clientId
        return id.isEmpty ? base : "\(base).\(id)"
    }

    private func persist() {
        guard !clientId.isEmpty else { return }
        sync.bind(clientId: clientId, generation: authGeneration, attemptId: engine.attempt?.id ?? "", restored: outbox)
        var snap = engine.snapshot()
        snap.boxing = boxingSession
        snap.exerciseTimerSeconds = exerciseTimerSeconds
        snap.exerciseTimerRunning = exerciseTimerRunning
        snap.exerciseTimerEndsAt = exerciseTimerEndsAt
        vault.saveSnapshot(snap, clientId: clientId)
        sync.persistSnapshot(snap)
        outbox.clientId = clientId
        let rejected = outbox.deadLetters.compactMap(\.op)
        engine.dropRejected(rejected)
        outbox.absorbEngine(engine.pendingOps, issued: engine.issuedRevision, highWater: engine.revisionHighWater)
        vault.saveOutbox(outbox)
        vault.savePrefs(engine.prefs, clientId: clientId)
    }

    private func persistPrograms() {
        vault.savePrograms(programs, history: history, clientId: clientId)
    }

    private func restoreAccountData() {
        guard !clientId.isEmpty else { return }
        programs = vault.loadPrograms(clientId: clientId)
        history = vault.loadHistory(clientId: clientId)
        if let snap = vault.loadSnapshot(clientId: clientId), snap.clientId == clientId, snap.phase != .idle {
            engine.restore(snap)
            restoreBoxing(from: snap)
        }
        outbox = vault.loadOutbox(clientId: clientId)
        if let prefs = vault.loadPrefs(clientId: clientId) {
            engine.prefs = prefs
        }
    }

    private func restoreBoxing(from snap: SessionSnapshot) {
        boxingSession = snap.boxing
        boxingSession?.tick()
        exerciseTimerSeconds = snap.exerciseTimerSeconds
        exerciseTimerRunning = snap.exerciseTimerRunning
        exerciseTimerEndsAt = snap.exerciseTimerEndsAt
        if exerciseTimerRunning, let ends = exerciseTimerEndsAt {
            exerciseTimerSeconds = max(0, Int(ceil(ends.timeIntervalSinceNow)))
            if exerciseTimerSeconds == 0 {
                exerciseTimerRunning = false
                exerciseTimerEndsAt = nil
            }
        }
        syncBoxingPublished()
    }

    private func restoreLocal() {
        // Signed out: do not show or upload another account's cached workout.
        guard KeychainStore.read(account: "access") != nil else { return }
        sync.restore(vault: vault, generation: authGeneration)
        clientId = sync.account.clientId
        guard !clientId.isEmpty else { return }
        signedIn = true
        restoreAccountData()
        if let snap = sync.snapshot, snap.clientId == clientId, snap.phase != .idle {
            engine.restore(snap)
            restoreBoxing(from: snap)
        }
        outbox = sync.queue
        sync.bind(clientId: clientId, generation: authGeneration, attemptId: engine.attempt?.id ?? "", restored: outbox)
        sync.refreshStatus(pendingEngineOps: !engine.pendingOps.isEmpty)
        syncStatus = sync.syncStatus
        if !outbox.isEmpty || !engine.pendingOps.isEmpty {
            syncStatus = .pendingSync
            flushOutbox()
        }
    }

    private func stillCurrent(startedGeneration: Int, startedClient: String, startedAttempt: String) -> Bool {
        WatchSyncCoordinator.acceptAsyncResult(
            started: WatchAccount(clientId: startedClient, generation: startedGeneration, attemptId: startedAttempt),
            current: WatchAccount(clientId: clientId, generation: authGeneration, attemptId: engine.attempt?.id ?? "")
        )
    }

    private func applyLaunchArguments() {
        // Screenshot and sample flags are Debug-only. A Release or TestFlight
        // build ignores them even if a launch argument is present.
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-SAMPLE_DATA") { sampleData = true }
        if args.contains("-TEST_ACCOUNT_DATA") { testAccountData = true }
        if let idx = args.firstIndex(of: "-screenshot"), args.indices.contains(idx + 1) {
            screenshotScene = args[idx + 1]
            if !testAccountData { sampleData = true }
        }
        #endif
    }

    private func applyScreenshotScene() {
        guard let scene = screenshotScene else { return }
        engine = SessionEngine()
        chooseDay = false
        showHelp = false
        showMetrics = false
        editingField = nil
        handoffFromPhone = false
        syncStatus = .savedLocally
        if testAccountData { loadFixture() } else { loadSample() }
        let program = screenshotProgram
        let day = screenshotDay
        switch scene {
        case "home":
            syncStatus = .synced
        case "resume":
            start(program: program, day: day)
            fillDraftFromPlaceholders()
            _ = engine.logSet()
            engine.parkForHome()
        case "choose":
            chooseDay = true
        case "exercise":
            start(program: program, day: day)
            beginEdit("weight")
        case "edit-weight":
            start(program: program, day: day)
            beginEdit("weight")
            crownValue = engine.placeholderWeightLbs() ?? 0
        case "superset":
            start(program: program, day: day)
            if let index = day.exercises.firstIndex(where: { WorkoutRules.supersetPosition(exercises: day.exercises, index: day.exercises.firstIndex(of: $0) ?? 0) != nil }) {
                engine.swipeToExercise(index)
            }
        case "unilateral-first":
            startUnilateral(program: program)
        case "unilateral-other":
            startUnilateral(program: program)
            fillDraftFromPlaceholders()
            if engine.currentDraft().weightLbs == nil {
                engine.editWeightLbs(10)
            }
            _ = engine.logSet()
        case "rest":
            start(program: program, day: day)
            fillDraftFromPlaceholders()
            _ = engine.logSet()
            engine.tick(seconds: 12)
        case "metrics":
            start(program: program, day: day)
            showMetrics = true
            heartRate = 128
            calories = 86
            engine.tick(seconds: 754)
        case "pause":
            start(program: program, day: day)
            pause()
        case "finish":
            start(program: program, day: day)
            fillDraftFromPlaceholders()
            _ = engine.logSet()
            engine.requestFinish()
        case "summary":
            start(program: program, day: day)
            finishEverySetForScreenshot()
            heartRate = 132
            calories = 94
            engine.tick(seconds: 756)
            confirmFinish(early: false)
        case "sync-local":
            start(program: program, day: day)
            syncStatus = .savedLocally
        case "sync-pending":
            start(program: program, day: day)
            syncStatus = .pendingSync
        case "sync-synced":
            start(program: program, day: day)
            engine.markSynced()
            syncStatus = .synced
        case "handoff":
            start(program: program, day: day)
            handoffFromPhone = true
        case "tip-home":
            tips.resetAll()
            tips.replay(.homeStart)
        case "tip-swipe":
            start(program: program, day: day)
            tips.replay(.swipeExercises)
        case "tip-crown":
            start(program: program, day: day)
            beginEdit("reps")
            tips.replay(.crownAdjust)
        case "recall-bench":
            start(program: program, day: day)
            if let index = day.exercises.firstIndex(where: { $0.name == "Barbell flat bench press" }) {
                engine.swipeToExercise(index)
            }
            _ = engine.recall(field: "weight")
            _ = engine.recall(field: "reps")
            beginEdit("weight")
        case "recall-row":
            if let pull = program.programDays.first(where: { $0.exercises.contains(where: { $0.name == "Barbell bent-over row" }) }) {
                start(program: program, day: pull)
                if let index = pull.exercises.firstIndex(where: { $0.name == "Barbell bent-over row" }) {
                    engine.swipeToExercise(index)
                }
                _ = engine.recall(field: "reps")
                _ = engine.recall(field: "weight")
                beginEdit("weight")
            }
        case "tip-hold":
            start(program: program, day: day)
            if let index = day.exercises.firstIndex(where: { exercise in
                WorkoutRules.previousPerformance(
                    logs: history,
                    exercise: exercise,
                    setNum: 1,
                    dayId: day.id
                ) != nil
            }) {
                engine.swipeToExercise(index)
            }
            tips.replay(.holdRecall)
        case "tip-log":
            start(program: program, day: day)
            fillDraftFromPlaceholders()
            tips.replay(.logSet)
        case "tip-rest":
            start(program: program, day: day)
            fillDraftFromPlaceholders()
            _ = engine.logSet()
            tips.replay(.restAlert)
        case "tip-superset":
            start(program: program, day: day)
            if let index = day.exercises.indices.first(where: { WorkoutRules.supersetPosition(exercises: day.exercises, index: $0) != nil }) {
                engine.swipeToExercise(index)
            }
            tips.replay(.supersetCrown)
        case "tip-metrics":
            start(program: program, day: day)
            tips.replay(.metricsSwipe)
        case "tip-offline":
            start(program: program, day: day)
            offline = true
            syncStatus = .savedLocally
            tips.replay(.offline)
        case "tip-synced":
            start(program: program, day: day)
            fillDraftFromPlaceholders()
            _ = engine.logSet()
            confirmFinish(early: true)
            syncStatus = .synced
            tips.replay(.synced)
        case "boxing":
            if let boxingDay = program.programDays.first(where: { $0.boxing != nil }) {
                start(program: program, day: boxingDay)
                boxingSecondsLeft = boxingDay.boxing?.roundSeconds
                boxingPhase = "idle"
            } else {
                start(program: program, day: day)
            }
        case "help":
            showHelp = true
        case "icons":
            break
        default:
            break
        }
        objectWillChange.send()
    }

    private func startUnilateral(program: SavedProgram) {
        for day in program.programDays {
            if let index = day.exercises.firstIndex(where: \.isUnilateral) {
                start(program: program, day: day)
                engine.swipeToExercise(index)
                return
            }
        }
        start(program: program, day: screenshotDay)
    }

    private func finishEverySetForScreenshot() {
        var guardCount = 0
        while engine.phase == .active && guardCount < 80 {
            guardCount += 1
            if engine.restRunning || (engine.restRemaining ?? 0) > 0 {
                engine.skipRest()
                continue
            }
            fillDraftFromPlaceholders()
            if engine.currentDraft().weightLbs == nil, engine.currentExercise.map(WorkoutRules.logKind) == .strength {
                engine.editWeightLbs(engine.placeholderWeightLbs() ?? 45)
            }
            if !engine.logSet() { break }
        }
        engine.skipRest()
    }

    private func fillDraftFromPlaceholders() {
        if let reps = engine.placeholderReps() { engine.editReps(reps) }
        if let weight = engine.placeholderWeightLbs() { engine.editWeightLbs(weight) }
        if let time = engine.currentExercise?.time { engine.editTime(time) }
        if let distance = engine.currentExercise?.distance { engine.editDistance(distance) }
    }

    private func haptic(_ type: WKHapticType) {
        WKInterfaceDevice.current().play(type)
    }

    var crownStep: Double {
        WorkoutRules.crownStep(
            field: editingField ?? "",
            prefs: engine.prefs,
            kind: currentLoadKind(),
            entered: crownValue
        )
    }

    var crownRange: ClosedRange<Double> {
        WorkoutRules.crownRange(field: editingField ?? "reps", prefs: engine.prefs)
    }

    private func parseSeconds(_ raw: String?) -> Int? {
        WorkoutRules.parseRestSeconds(raw)
    }

    private func parseDistance(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let match = raw.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression)
        return match.flatMap { Double(raw[$0]) }
    }
}
