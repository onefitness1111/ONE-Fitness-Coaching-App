import Foundation
import SwiftUI
import WatchKit

@MainActor
final class WatchSessionStore: ObservableObject {
    @Published var engine = SessionEngine()
    @Published var programs: [SavedProgram] = []
    @Published var history: [WorkoutLogEntry] = []
    @Published var signedIn = false
    @Published var clientId = ""
    @Published var syncStatus: SyncStatus = .savedLocally
    @Published var heartRate: Int?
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
    @Published var boxingRound = 1
    @Published var boxingSecondsLeft: Int?
    @Published var boxingPhase: String = "idle"
    @Published var boxingTimerRunning = false
    @Published var offline = false
    @Published var handoffFromPhone = false
    private var pendingStart: (String, String, String)?
    private var pendingFinish: WorkoutLogEntry?
    private var livePoll: Timer?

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

    func bootstrap() {
        applyLaunchArguments()
        restoreTips()
        if screenshotScene == nil {
            restoreLocal()
        }
        WatchConnectivityBridge.shared.store = self
        WatchConnectivityBridge.shared.activate()
        HealthWorkoutController.shared.store = self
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
        guard let program = programs.first(where: { $0.status == "active" }),
              let day = nextDay(in: program) else {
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
        boxingRound = 1
        boxingSecondsLeft = day.boxing?.roundSeconds
        boxingPhase = "idle"
        boxingTimerRunning = false
        engine.start(program: program, day: day, attempt: attempt, history: history, clientId: clientId)
        handoffFromPhone = false
        persist()
        WatchConnectivityBridge.shared.sendSession()
        startLivePoll()
        HealthWorkoutController.shared.start(attemptId: attempt.id)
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
        if engine.logSet() {
            haptic(.success)
            persist()
            flushOutbox()
            WatchConnectivityBridge.shared.sendSession()
            objectWillChange.send()
            refreshTips()
            startLivePoll()
        } else {
            haptic(.retry)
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
        // Keep an unsynced finish. Leaving the summary must not drop it.
        if pendingFinish == nil {
            engine = SessionEngine()
        }
        showMetrics = false
        persist()
        objectWillChange.send()
    }

    func cancelFinish() {
        engine.cancelFinish()
        objectWillChange.send()
    }

    func pause() {
        engine.pause()
        HealthWorkoutController.shared.pause()
        persist()
        haptic(.click)
    }

    func resumeFromPause() {
        engine.resume()
        HealthWorkoutController.shared.resume()
        persist()
        haptic(.click)
    }

    func confirmFinish(early: Bool) {
        if let entry = engine.finish(early: early, heartRate: heartRate, calories: calories) {
            history.removeAll { $0.id == entry.id }
            history.insert(entry, at: 0)
            persistPrograms()
            HealthWorkoutController.shared.end(attemptId: engine.attempt?.id ?? "")
            pendingFinish = entry
            persist()
            saveFinishedWorkout(entry)
            haptic(.success)
        }
    }

    private func saveFinishedWorkout(_ entry: WorkoutLogEntry) {
        guard !sampleData, !testAccountData else { return }
        guard let token = KeychainStore.read(account: "access"), !clientId.isEmpty else {
            syncStatus = .pendingSync
            return
        }
        let account = clientId
        Task {
            do {
                try await BackendClient.shared.appendWorkoutLog(
                    clientId: account,
                    entry: entry,
                    accessToken: token
                )
                guard self.clientId == account else { return }
                pendingFinish = nil
                syncStatus = .synced
                WatchConnectivityBridge.shared.sendFinish(attemptId: entry.id)
                persist()
            } catch {
                syncStatus = .pendingSync
            }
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
        if exerciseTimerRunning, var left = exerciseTimerSeconds {
            left -= 1
            exerciseTimerSeconds = max(0, left)
            if left <= 0 { exerciseTimerRunning = false }
        }
        tickBoxing()
        objectWillChange.send()
    }

    func skipBoxingPhase() {
        boxingSecondsLeft = 1
        tickBoxing()
    }

    func logBoxingRounds() {
        let rounds = max(boxingRound, 1)
        engine.editReps(rounds)
        if let clock = engine.day?.boxing {
            engine.editTime(WorkoutRules.formatRestClock(clock.roundSeconds))
        }
        logSet()
    }

    func startBoxingTimer() {
        guard let clock = engine.day?.boxing else { return }
        boxingRound = 1
        boxingPhase = "work"
        boxingSecondsLeft = clock.roundSeconds
        boxingTimerRunning = true
        haptic(.click)
        objectWillChange.send()
    }

    private func tickBoxing() {
        guard boxingTimerRunning, var left = boxingSecondsLeft, let clock = engine.day?.boxing else { return }
        left -= 1
        if left > 0 {
            boxingSecondsLeft = left
            return
        }
        if boxingPhase == "work" {
            if boxingRound >= clock.totalRounds {
                boxingSecondsLeft = 0
                boxingTimerRunning = false
                boxingPhase = "done"
                haptic(.notification)
                return
            }
            boxingPhase = "break"
            boxingSecondsLeft = clock.breakSeconds
            haptic(.notification)
            return
        }
        boxingRound += 1
        boxingPhase = "work"
        boxingSecondsLeft = clock.roundSeconds
        haptic(.click)
    }

    func startExerciseTimer() {
        let prescribed = WorkoutRules.parseRestSeconds(engine.currentExercise?.time) ?? 40
        exerciseTimerSeconds = prescribed
        exerciseTimerRunning = true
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
        if preview {
            guard let partner = engine.partnerIndex else { return }
            if previewReturnIndex == nil { previewReturnIndex = engine.exerciseIndex }
            engine.swipeToExercise(partner)
        } else if let back = previewReturnIndex {
            previewReturnIndex = nil
            engine.swipeToExercise(back)
        }
    }

    func commitCrownPreview() {
        previewReturnIndex = nil
        engine.setCrownPreview(false)
    }

    func applyRemoteStart(programId: String, dayId: String, attemptId: String) {
        guard let program = programs.first(where: { $0.id == programId }),
              let day = program.programDays.first(where: { $0.id == dayId }) else {
            pendingStart = (programId, dayId, attemptId)
            return
        }
        if engine.attempt?.id == attemptId, engine.phase == .active || engine.phase == .paused { return }
        let attempt = WorkoutAttempt(id: attemptId, clientId: clientId, programId: programId, dayId: dayId)
        engine.start(program: program, day: day, attempt: attempt, history: history, clientId: clientId)
        handoffFromPhone = true
        persist()
        startLivePoll()
        HealthWorkoutController.shared.start(attemptId: attemptId)
        Task { await pullLiveSets(jump: true) }
    }

    func applyRemoteFinish(attemptId: String) {
        guard engine.attempt?.id == attemptId else { return }
        guard engine.phase == .active || engine.phase == .paused || engine.phase == .finishing else { return }
        _ = engine.finish(early: true, heartRate: heartRate, calories: calories)
        HealthWorkoutController.shared.end(attemptId: attemptId)
        persist()
        objectWillChange.send()
    }

    func applyAuth(clientId: String, accessToken: String, prefs: WeightLoggingPrefs? = nil) {
        guard !clientId.isEmpty, !accessToken.isEmpty else { return }
        if !self.clientId.isEmpty, self.clientId != clientId {
            clearSession()
        }
        self.clientId = clientId
        signedIn = true
        if let prefs { engine.prefs = prefs }
        restoreAccountData()
        KeychainStore.save(accessToken, account: "access")
        KeychainStore.delete(account: "refresh")
        UserDefaults.standard.set(clientId, forKey: "onefitness.watch.client")
        Task {
            await refreshFromBackendIfPossible()
            if let pending = pendingStart {
                pendingStart = nil
                applyRemoteStart(programId: pending.0, dayId: pending.1, attemptId: pending.2)
            }
        }
    }

    func clearSession() {
        // Unsynced work stays on disk under this account. It is not uploaded
        // after sign-out, and another account cannot see it.
        persist()
        persistPrograms()
        KeychainStore.delete(account: "access")
        KeychainStore.delete(account: "refresh")
        signedIn = false
        clientId = ""
        programs = []
        history = []
        engine = SessionEngine()
        pendingFinish = nil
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
            let rows = try await BackendClient.shared.loadLiveSets(
                clientId: clientId,
                dayId: day.id,
                programId: program.id,
                date: engine.logDate,
                accessToken: token
            )
            let editing = editingField
            for row in rows {
                if row["ended_at"] is String, engine.attempt != nil, engine.phase == .active {
                    let rowAttempt = row["attempt_id"] as? String
                    if rowAttempt == nil || rowAttempt == engine.attempt?.id {
                        applyRemoteFinish(attemptId: engine.attempt?.id ?? "")
                        return
                    }
                }
                if let rowAttempt = row["attempt_id"] as? String, rowAttempt != engine.attempt?.id {
                    continue
                }
                let exerciseKey = row["exercise_name"] as? String ?? ""
                let setNum = row["set_num"] as? Int ?? 0
                guard setNum > 0 else { continue }
                let exerciseId = engine.exercises.first(where: {
                    $0.id == exerciseKey || $0.exerciseId == exerciseKey || $0.name == exerciseKey
                })?.id ?? exerciseKey
                if editing == nil || engine.setNum != setNum || engine.currentExercise?.id != exerciseId {
                    if let at = Self.parseDate(row["reps_at"]) {
                        let reps = (row["reps"] as? NSNumber)?.doubleValue
                        engine.applyRemote(exerciseId: exerciseId, setNum: setNum, field: "reps", value: reps, at: at)
                    }
                    if let at = Self.parseDate(row["weight_at"]) {
                        let weight = (row["weight"] as? NSNumber)?.doubleValue
                        engine.applyRemote(exerciseId: exerciseId, setNum: setNum, field: "weight", value: weight, at: at)
                    }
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
        do {
            let payload = try await BackendClient.shared.loadClient(clientId: clientId, accessToken: token)
            programs = payload.programs
            history = payload.logs
            persistPrograms()
            syncStatus = .synced
        } catch {
            syncStatus = engine.pendingOps.isEmpty ? .savedLocally : .pendingSync
        }
    }

    func flushOutbox() {
        guard !engine.pendingOps.isEmpty else {
            syncStatus = .savedLocally
            return
        }
        syncStatus = .pendingSync
        Task {
            guard signedIn, let token = KeychainStore.read(account: "access") else { return }
            let sending = engine.pendingOps
            let account = clientId
            do {
                try await BackendClient.shared.flush(ops: sending, accessToken: token)
                guard self.clientId == account else { return }
                engine.markSynced(sent: sending)
                syncStatus = engine.pendingOps.isEmpty ? .synced : .pendingSync
                persist()
                if let pendingFinish { saveFinishedWorkout(pendingFinish) }
            } catch {
                syncStatus = .pendingSync
            }
        }
    }

    private func nextDay(in program: SavedProgram) -> ProgramDay? {
        guard program.status == "active" else { return nil }
        let committed = program.programDays.filter { !$0.suggested }
        let done = currentCycleCompleted(program: program)
        return committed.first { !done.contains($0.id) } ?? committed.first
    }

    private func currentCycleCompleted(program: SavedProgram) -> Set<String> {
        let gate = Set(program.programDays.filter { !$0.suggested }.map(\.id))
        let sessions = history
            .filter { $0.programId == program.id && gate.contains($0.dayId) && $0.exercises.contains { exercise in exercise.sets.contains(where: \.completed) } }
            .sorted { ($0.loggedAt ?? $0.date) < ($1.loggedAt ?? $1.date) }
        var completed = Set<String>()
        for session in sessions {
            completed.insert(session.dayId)
            if gate.isSubset(of: completed) { completed.removeAll() }
        }
        return completed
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
        syncStatus = engine.syncStatus
        if let data = try? JSONEncoder().encode(engine.snapshot()) {
            UserDefaults.standard.set(data, forKey: scoped(snapshotKey))
        }
        if let pendingFinish, let data = try? JSONEncoder().encode(pendingFinish) {
            UserDefaults.standard.set(data, forKey: scoped(snapshotKey) + ".finish")
        } else if pendingFinish == nil {
            UserDefaults.standard.removeObject(forKey: scoped(snapshotKey) + ".finish")
        }
    }

    private func persistPrograms() {
        guard !clientId.isEmpty else { return }
        if let data = try? JSONEncoder().encode(programs) {
            UserDefaults.standard.set(data, forKey: scoped(programKey))
        }
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: scoped(programKey) + ".history")
        }
    }

    private func restoreAccountData() {
        guard !clientId.isEmpty else { return }
        if let data = UserDefaults.standard.data(forKey: scoped(programKey)),
           let saved = try? JSONDecoder().decode([SavedProgram].self, from: data) {
            programs = saved
        }
        if let data = UserDefaults.standard.data(forKey: scoped(programKey) + ".history"),
           let saved = try? JSONDecoder().decode([WorkoutLogEntry].self, from: data) {
            history = saved
        }
        if let data = UserDefaults.standard.data(forKey: scoped(snapshotKey)),
           let snap = try? JSONDecoder().decode(SessionSnapshot.self, from: data),
           snap.clientId == clientId,
           snap.phase != .idle {
            engine.restore(snap)
        }
        if let data = UserDefaults.standard.data(forKey: scoped(snapshotKey) + ".finish"),
           let entry = try? JSONDecoder().decode(WorkoutLogEntry.self, from: data) {
            pendingFinish = entry
        }
    }

    private func restoreLocal() {
        // Signed out: do not show or upload another account's cached workout.
        guard KeychainStore.read(account: "access") != nil else { return }
        clientId = UserDefaults.standard.string(forKey: "onefitness.watch.client") ?? ""
        guard !clientId.isEmpty else { return }
        signedIn = true
        restoreAccountData()
        if pendingFinish != nil || !engine.pendingOps.isEmpty {
            syncStatus = .pendingSync
            flushOutbox()
        }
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
        guard editingField == "weight" else { return 1 }
        if engine.prefs.unit == .kg { return 2.5 }
        let kind = currentLoadKind()
        if kind.isDumbbell, crownValue <= 20 { return 2.5 }
        return 5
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
