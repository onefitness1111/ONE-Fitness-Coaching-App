import Foundation
import HealthKit
import Network
import SwiftUI
import WatchKit

final class StoreHealthRecorder: WatchHealthRecording {
    var recordedAttemptIds: [String] { [] }

    func start(attemptId: String, activity: WatchActivityKind) {
        HealthWorkoutController.shared.start(
            attemptId: attemptId,
            activityType: activity == .boxing ? .boxing : .traditionalStrengthTraining
        )
    }

    func end(attemptId: String) {
        HealthWorkoutController.shared.end(attemptId: attemptId)
    }

    func recover() {
        HealthWorkoutController.shared.recoverActiveWorkoutSession()
    }

    func discard(attemptId: String) {
        HealthWorkoutController.shared.discard(attemptId: attemptId)
    }
}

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
    /// One place for SwiftUI updates after a store or runtime mutation.
    func changed() {
        objectWillChange.send()
    }

    static weak var sharedForLaunch: WatchSessionStore?
    let runtime: WatchRuntime
    var engine: SessionEngine {
        get { runtime.engine }
        set { runtime.engine = newValue }
    }
    var programs: [SavedProgram] {
        get { runtime.programs }
        set { runtime.programs = newValue }
    }
    var history: [WorkoutLogEntry] {
        get { runtime.history }
        set { runtime.history = newValue }
    }
    var signedIn: Bool {
        get { runtime.signedIn }
        set { runtime.signedIn = newValue }
    }
    var clientId: String {
        get { runtime.clientId }
        set { runtime.clientId = newValue }
    }
    var syncStatus: SyncStatus {
        get { runtime.syncStatus }
        set { runtime.syncStatus = newValue }
    }
    var statusMessage: String? {
        get { runtime.statusMessage }
        set { runtime.statusMessage = newValue }
    }
    var handoffFromPhone: Bool {
        get { runtime.handoffFromPhone }
        set { runtime.handoffFromPhone = newValue }
    }
    var exerciseTimerSeconds: Int? { runtime.exerciseTimerSeconds }
    var exerciseTimerRunning: Bool { runtime.exerciseTimerRunning }
    var boxingRound: Int { runtime.boxing?.round ?? 1 }
    var boxingSecondsLeft: Int? { runtime.boxing?.secondsLeft }
    var boxingPhase: String { runtime.boxing?.phase ?? "idle" }
    var boxingTimerRunning: Bool { runtime.boxing?.running ?? false }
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
    @Published var confirmLeaveWorkout = false
    @Published var showHelp = false
    @Published var tips = TipDirector()
    @Published var offline = false
    @Published var showRejectedChanges = false
    private var sync: WatchSyncCoordinator { runtime.sync }
    private var livePoll: Timer?
    private var vault: AccountVault { runtime.vault }
    private var authGeneration: Int { runtime.generation }
    private var pathMonitor: NWPathMonitor?
    var logSetHint: String?

    init(
        storage: WatchStorage = UserDefaultsStorage(),
        backend: WatchBackend = BackendClient.shared,
        health: WatchHealthRecording = StoreHealthRecorder(),
        token: @escaping () -> String? = { KeychainStore.read(account: "access") }
    ) {
        runtime = WatchRuntime(
            storage: storage,
            backend: backend,
            health: health,
            token: token,
            capabilityOn: { BackendClient.shared.migrationApplied }
        )
    }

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

    var showsWorkoutBackButton: Bool {
        engine.phase == .active && !confirmLeaveWorkout
    }

    /// In-workout tips sit in the middle of the screen so they do not cover
    /// the status row or the bottom action.
    var centersWorkoutTips: Bool {
        showingWorkout && !confirmLeaveWorkout && !showHelp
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
            changed()
            return
        }
        start(program: program, day: day)
    }

    func start(program: SavedProgram, day: ProgramDay) {
        guard program.status == "active" else {
            statusMessage = "That program is not active."
            return
        }
        runtime.start(program: program, day: day)
        WatchConnectivityBridge.shared.sendSession()
        startLivePoll()
        haptic(.click)
        changed()
        refreshTips()
    }

    func resume() {
        engine.resumeExisting()
        persist()
        haptic(.click)
        changed()
    }

    func logSet() {
        commitCrownPreview()
        // A logged set with the same values stays quiet. No edit is sent.
        if engine.reviewingLoggedSet && !engine.reviewValuesDifferFromLogged {
            return
        }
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
                changed()
                return
            }
            engine.editTime(WorkoutRules.formatRestClock(elapsed))
        }
        if engine.logSet() {
            editingField = nil
            runtime.clearExerciseTimer()
            logSetHint = nil
            haptic(.success)
            persist()
            flushOutbox()
            WatchConnectivityBridge.shared.sendSession()
            changed()
            refreshTips()
            startLivePoll()
        } else {
            logSetHint = unavailableLogReason()
            haptic(.retry)
            changed()
        }
    }

    func undo() {
        editingField = nil
        engine.undoLastSet()
        persist()
        flushOutbox()
        haptic(.click)
        changed()
    }

    func skipRest() {
        engine.skipRest()
        persist()
        haptic(.click)
        changed()
    }

    func requestFinish() {
        engine.requestFinish()
        changed()
    }

    var hasLoggedSet: Bool {
        if (runtime.boxing?.finishedRounds ?? 0) > 0 { return true }
        return engine.logged.values.contains { sets in
            sets.values.contains { $0.completed || $0.firstSideReps != nil }
        }
    }

    func requestLeaveWorkout() {
        guard engine.phase == .active else { return }
        if hasLoggedSet {
            confirmLeaveWorkout = true
            changed()
            return
        }
        Task { await abandonEmptyWorkout() }
    }

    func cancelLeaveWorkout() {
        confirmLeaveWorkout = false
        changed()
    }

    func confirmLeaveLoggedWorkout() {
        confirmLeaveWorkout = false
        Task { await finishLoggedWorkoutForChooseDay() }
    }

    /// No set has been logged. End the open attempt the same way discard does,
    /// so the phone and coach live view do not keep an empty workout.
    private func abandonEmptyWorkout() async {
        let attemptId = engine.attempt?.id ?? ""
        livePoll?.invalidate()
        livePoll = nil
        editingField = nil
        showMetrics = false
        await runtime.discardWorkout()
        if !attemptId.isEmpty {
            WatchConnectivityBridge.shared.sendFinish(attemptId: attemptId)
        }
        WatchConnectivityBridge.shared.sendSession()
        chooseDay = true
        haptic(.click)
        changed()
        refreshTips()
    }

    /// Logged sets stay on the existing finish path. After that save, Choose Day
    /// can open because the finished session is no longer active.
    private func finishLoggedWorkoutForChooseDay() async {
        let incomplete = !engine.prescribedSetsComplete()
        guard await runtime.finishAfterReconcile(early: incomplete, heartRate: heartRate, calories: calories) != nil else {
            changed()
            return
        }
        let report = await runtime.flush()
        for id in report.sentFinishes {
            WatchConnectivityBridge.shared.sendFinish(attemptId: id)
        }
        runtime.leaveSummary()
        showMetrics = false
        persist()
        WatchConnectivityBridge.shared.sendSession()
        chooseDay = true
        haptic(.success)
        changed()
        refreshTips()
    }

    func leaveSummary() {
        // The finish stays in the account outbox. The engine can leave summary.
        runtime.leaveSummary()
        showMetrics = false
        persist()
        changed()
        flushOutbox()
    }

    func cancelFinish() {
        engine.cancelFinish()
        changed()
    }

    func pause() {
        engine.pause()
        runtime.pauseTimers()
        HealthWorkoutController.shared.pause()
        persist()
        haptic(.click)
        changed()
    }

    func resumeFromPause() {
        engine.resume()
        runtime.resumeTimers()
        HealthWorkoutController.shared.resume()
        persist()
        haptic(.click)
        changed()
    }

    func confirmFinish(early: Bool) {
        Task { await finishAfterReconcile(early: early) }
    }

    private func finishAfterReconcile(early: Bool) async {
        if await runtime.finishAfterReconcile(early: early, heartRate: heartRate, calories: calories) != nil {
            flushOutbox()
            haptic(.success)
            changed()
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
            engine.editDistance(distanceText(crownValue))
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
            editingField = nil
            haptic(.click)
            persist()
            changed()
        }
    }

    private var lastSwipeAt = Date.distantPast

    func swipe(_ delta: Int) {
        editingField = nil
        // Rest is a pause on the live set. A left swipe there should not
        // skip ahead to the next exercise.
        if engine.showsRestScreen && delta > 0 { return }
        // Overlay and the screen underneath can both see the same drag.
        let now = Date()
        if now.timeIntervalSince(lastSwipeAt) < 0.35 { return }
        lastSwipeAt = now
        engine.swipeBy(delta)
        persist()
        haptic(.click)
        refreshTips()
        changed()
    }

    func persistAfterReview() {
        persist()
    }

    func tick() {
        engine.tick()
        if engine.restRemaining == 0 && engine.restTotal != nil && !engine.restRunning {
            haptic(.notification)
            engine.skipRest()
        }
        runtime.tickExerciseTimer()
        runtime.tickBoxing()
        changed()
    }

    func skipBoxingPhase() {
        runtime.skipBoxingPhase()
        changed()
    }

    func logBoxingRounds() {
        completeBoxingRound()
    }

    func finishBoxingDay() {
        guard runtime.finishBoxingDay() else {
            logSetHint = "Finish a round, then log it."
            changed()
            return
        }
        flushOutbox()
        requestFinish()
        changed()
    }

    func completeBoxingRound() {
        runtime.completeBoxingRound()
        haptic(.success)
        changed()
    }

    func startBoxingTimer() {
        runtime.startBoxingTimer()
        haptic(.click)
        changed()
    }

    func startExerciseTimer() {
        runtime.startExerciseTimer()
        haptic(.click)
        changed()
    }

    func stopExerciseTimer(writeElapsed: Bool = true) {
        runtime.stopExerciseTimer(writeElapsed: writeElapsed)
        haptic(.click)
        changed()
    }

    func refreshTips() {
        if screenshotScene?.hasPrefix("tip-") == true { return }
        if screenshotScene != nil && screenshotScene?.hasPrefix("tip-") != true {
            return
        }
        tips.consider(currentMoment())
        changed()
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
        changed()
    }

    func replayTip(_ tip: WatchTip) {
        showHelp = false
        tips.replay(tip)
        haptic(.click)
        changed()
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
                roundsCompleted: boxingRound,
                requiresWeight: exercise.map(WorkoutRules.requiresWeight) ?? false,
                requiresAssist: exercise.map(WorkoutRules.showsAssistBox) ?? false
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
        changed()
    }

    func commitCrownPreview() {
        previewReturnIndex = nil
        engine.focusDisplayedExercise()
    }

    func applyRemoteStart(programId: String, dayId: String, attemptId: String, senderClientId: String) {
        let known = programs.contains { program in
            program.id == programId && program.programDays.contains { $0.id == dayId }
        }
        if !known { refreshProgramsIfNeeded(force: true) }
        runtime.applyRemoteStart(programId: programId, dayId: dayId, attemptId: attemptId, senderClientId: senderClientId)
        startLivePoll()
        Task { await pullLiveSets(jump: true) }
        changed()
    }

    func applyRemoteFinish(attemptId: String, senderClientId: String = "") {
        runtime.applyRemoteFinish(attemptId: attemptId, senderClientId: senderClientId, heartRate: heartRate, calories: calories)
        flushOutbox()
        changed()
    }

    func applyPrograms(_ programs: [SavedProgram], history: [WorkoutLogEntry] = []) {
        runtime.applyPrograms(programs, history: history.isEmpty ? runtime.history : history)
        changed()
    }

    func applyAuth(clientId: String, accessToken: String, prefs: WeightLoggingPrefs? = nil) {
        guard WatchSyncCoordinator.acceptAuth(clientId: clientId, accessToken: accessToken, serverUserId: nil) else { return }
        runtime.applyAuth(clientId: clientId, accessToken: accessToken, prefs: prefs)
        KeychainStore.save(accessToken, account: "access")
        KeychainStore.delete(account: "refresh")
        let generation = runtime.generation
        Task {
            await refreshFromBackendIfPossible()
            guard self.runtime.generation == generation, self.clientId == clientId else { return }
            if let pending = sync.takePendingStart(clientId: clientId, generation: runtime.generation) {
                applyRemoteStart(programId: pending.programId, dayId: pending.dayId, attemptId: pending.attemptId, senderClientId: pending.clientId)
            }
            flushOutbox()
        }
        changed()
    }

    func clearSession() {
        // Unsynced work stays on disk under this account. It is not uploaded
        // after sign-out, and another account cannot see it.
        runtime.signOut()
        KeychainStore.delete(account: "access")
        KeychainStore.delete(account: "refresh")
        livePoll?.invalidate()
        changed()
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
        await runtime.pullLiveSets(jump: jump, editingField: editingField)
        changed()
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
                syncStatus = .actionRequired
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
            if let library = try? await BackendClient.shared.loadExerciseLibrary(accessToken: token), !library.isEmpty {
                guard self.authGeneration == generation, self.clientId == account else { return }
                runtime.applyLibrary(library)
            }
            let payload = try await BackendClient.shared.loadClient(clientId: clientId, accessToken: token)
            guard self.authGeneration == generation, self.clientId == account else { return }
            runtime.applyPrograms(payload.programs, history: payload.logs)
            runtime.refreshStatus()
            changed()
        } catch {
            syncStatus = engine.pendingOps.isEmpty ? .savedLocally : .pendingSync
        }
    }

    func flushOutbox() {
        let token = KeychainStore.read(account: "access")
        let hasWork = !runtime.sync.queue.isEmpty || !engine.pendingOps.isEmpty
        if signedIn, let token, !token.isEmpty, hasWork {
            runtime.syncStatus = .pendingSync
        } else {
            runtime.refreshStatus()
        }
        Task {
            if let token, !token.isEmpty {
                await BackendClient.shared.refreshCapability(accessToken: token, force: true)
            }
            let started = WatchAccount(clientId: clientId, generation: runtime.generation, attemptId: engine.attempt?.id ?? "")
            let report = await runtime.flush()
            guard WatchSyncCoordinator.acceptFlushResult(
                started: started,
                current: WatchAccount(clientId: clientId, generation: runtime.generation, attemptId: engine.attempt?.id ?? "")
            ) else { return }
            for id in report.sentFinishes {
                WatchConnectivityBridge.shared.sendFinish(attemptId: id)
            }
            changed()
        }
    }

    func retryRejectedChanges() {
        runtime.retryDeadLetters()
        showRejectedChanges = false
        flushOutbox()
        changed()
    }

    func dismissRejectedChanges() {
        runtime.dismissDeadLetters()
        showRejectedChanges = false
        changed()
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
            return WorkoutRules.showsAssistBox(exercise)
                ? "Enter reps and assist, then log the set."
                : "Enter reps, then log the set."
        case .timed:
            return WorkoutRules.requiresWeight(exercise)
                ? "Enter a time and weight, then log the set."
                : "Enter a time, then log the set."
        case .distance:
            return WorkoutRules.requiresWeight(exercise)
                ? "Enter a distance and weight, then log the set."
                : "Enter a distance, then log the set."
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
        runtime.persist()
    }

    private func persistPrograms() {
        runtime.persistPrograms()
    }

    private func restoreLocal() {
        // Signed out: do not show or upload another account's cached workout.
        runtime.restoreLocal()
        if !runtime.sync.queue.isEmpty || !engine.pendingOps.isEmpty {
            runtime.syncStatus = .pendingSync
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
        confirmLeaveWorkout = false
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
        case "weight-box":
            let press = ExercisePrescription(
                id: "rx-low-foot",
                name: "Low-foot leg press",
                exerciseId: "ex-low-foot-leg-press",
                sets: 3,
                reps: 10,
                rest: "90",
                equipment: ["Leg Press Machine"]
            )
            let pressDay = ProgramDay(id: "legs", title: "Legs", exercises: [press])
            let pressProgram = SavedProgram(id: "prog-weight-box", name: "Legs", programDays: [pressDay])
            programs = [pressProgram]
            start(program: pressProgram, day: pressDay)
        case "weight-carry":
            let carry = ExercisePrescription(
                id: "rx-farmer",
                name: "Farmer carry",
                exerciseId: "ex-farmer-carry",
                sets: 3,
                reps: 0,
                time: "40s",
                rest: "60",
                equipment: ["Dumbbell"]
            )
            let carryDay = ProgramDay(id: "carry", title: "Carry", exercises: [carry])
            let carryProgram = SavedProgram(id: "prog-weight-carry", name: "Carry", programDays: [carryDay])
            programs = [carryProgram]
            start(program: carryProgram, day: carryDay)
        case "assist-box":
            let assisted = ExercisePrescription(
                id: "rx-assisted-pull",
                name: "Assisted pull-up",
                exerciseId: "ex-assisted-pull-up",
                sets: 3,
                reps: 8,
                rest: "90",
                equipment: ["Assisted Pull-Up Machine"]
            )
            let assistDay = ProgramDay(id: "pull", title: "Pull", exercises: [assisted])
            let assistProgram = SavedProgram(id: "prog-assist-box", name: "Pull", programDays: [assistDay])
            programs = [assistProgram]
            start(program: assistProgram, day: assistDay)
        case "long-name":
            start(program: program, day: day)
            engine.editReps(10)
            engine.editWeightLbs(40)
        case "leave-confirm":
            start(program: program, day: day)
            fillDraftFromPlaceholders()
            if engine.currentDraft().weightLbs == nil {
                engine.editWeightLbs(engine.placeholderWeightLbs() ?? 45)
            }
            _ = engine.logSet()
            engine.skipRest()
            confirmLeaveWorkout = true
        case "edit-weight":
            start(program: program, day: day)
            beginEdit("weight")
            crownValue = engine.placeholderWeightLbs() ?? 0
        case "superset", "superset-preview":
            start(program: program, day: day)
            if let index = day.exercises.firstIndex(where: { WorkoutRules.supersetPosition(exercises: day.exercises, index: day.exercises.firstIndex(of: $0) ?? 0) != nil }) {
                engine.swipeToExercise(index)
            }
            if scene == "superset-preview" {
                previewSupersetPartner(true)
            }
        case "timed":
            start(program: program, day: day)
            if let index = day.exercises.firstIndex(where: { WorkoutRules.logKind($0) == .timed }) {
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
        case "relog":
            start(program: program, day: day)
            fillDraftFromPlaceholders()
            _ = engine.logSet()
            engine.swipeBy(-1)
            if let reps = engine.currentDraft().reps {
                engine.editReps(reps + 2)
            }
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
            } else {
                start(program: program, day: day)
            }
        case "rejected":
            start(program: program, day: day)
            runtime.syncStatus = .heldChanges
            runtime.statusMessage = "Couldn't save"
            showRejectedChanges = true
        case "help":
            showHelp = true
        case "icons":
            break
        default:
            break
        }
        changed()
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
            if engine.currentDraft().weightLbs == nil, engine.currentExercise.map(WorkoutRules.showsLoadInput) == true {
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

    private func distanceText(_ value: Double) -> String {
        let prescribed = engine.displayedExercise?.distance ?? engine.currentExercise?.distance ?? ""
        let unit = prescribed.drop(while: { $0.isNumber || $0 == "." || $0 == " " })
        let suffix = unit.isEmpty ? "m" : String(unit)
        return String(format: "%.0f %@", value, suffix)
    }

    private var lastProgramRefresh = Date.distantPast

    func refreshProgramsIfNeeded(force: Bool = false) {
        if !force, Date().timeIntervalSince(lastProgramRefresh) < 30 { return }
        lastProgramRefresh = Date()
        Task { await refreshFromBackendIfPossible() }
    }

    private func parseDistance(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let match = raw.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression)
        return match.flatMap { Double(raw[$0]) }
    }
}
