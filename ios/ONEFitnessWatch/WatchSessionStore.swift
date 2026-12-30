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
    @Published var chooseDay = false
    @Published var statusMessage: String?
    @Published var showHelp = false
    @Published var tips = TipDirector()
    @Published var exerciseTimerSeconds: Int?
    @Published var exerciseTimerRunning = false
    @Published var boxingRound = 1
    @Published var offline = false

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
        restoreLocal()
        WatchConnectivityBridge.shared.store = self
        WatchConnectivityBridge.shared.activate()
        HealthWorkoutController.shared.store = self
        if sampleData {
            loadSample()
            applyScreenshotScene()
        } else {
            Task { await refreshFromBackendIfPossible() }
        }
        startClock()
        refreshTips()
    }

    func loadSample() {
        sampleData = true
        signedIn = true
        clientId = SampleData.clientId
        programs = [SampleData.program]
        history = [SampleData.lastPush]
        persistPrograms()
    }

    func startNextWorkout() {
        guard let program = programs.first(where: { $0.status == "active" }) ?? programs.first,
              let day = nextDay(in: program) else {
            statusMessage = "No workout day is ready."
            return
        }
        start(program: program, day: day)
    }

    func start(program: SavedProgram, day: ProgramDay) {
        let attempt = WorkoutAttempt(
            id: UUID().uuidString,
            clientId: clientId,
            programId: program.id,
            dayId: day.id
        )
        engine.start(program: program, day: day, attempt: attempt, history: history, clientId: clientId)
        persist()
        WatchConnectivityBridge.shared.sendSession()
        HealthWorkoutController.shared.start()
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
        if engine.logSet() {
            haptic(.success)
            persist()
            flushOutbox()
            WatchConnectivityBridge.shared.sendSession()
            objectWillChange.send()
            refreshTips()
        } else {
            haptic(.retry)
        }
    }

    func undo() {
        engine.undoLastSet()
        persist()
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
        if engine.finish(early: early, heartRate: heartRate, calories: calories) != nil {
            HealthWorkoutController.shared.end(attemptId: engine.attempt?.id ?? "")
            persist()
            WatchConnectivityBridge.shared.sendSession()
            haptic(.success)
        }
    }

    func beginEdit(_ field: String) {
        editingField = field
        let draft = engine.currentDraft()
        switch field {
        case "reps":
            crownValue = Double(draft.reps ?? engine.placeholderReps() ?? 0)
        case "weight":
            crownValue = draft.weightLbs ?? engine.placeholderWeightLbs() ?? 0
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
        objectWillChange.send()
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
        tips.presentDeferred(currentMoment())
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
            WorkoutRules.lastTimeFor(logs: history, exerciseName: $0.name, setNum: 1, exerciseId: $0.exerciseId)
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
            boxingTimerRunning: false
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

    func applyRemoteStart(programId: String, dayId: String, attemptId: String) {
        guard let program = programs.first(where: { $0.id == programId }),
              let day = program.programDays.first(where: { $0.id == dayId }) else { return }
        if engine.attempt?.id == attemptId { return }
        let attempt = WorkoutAttempt(id: attemptId, clientId: clientId, programId: programId, dayId: dayId)
        engine.start(program: program, day: day, attempt: attempt, history: history, clientId: clientId)
        persist()
    }

    func applyAuth(clientId: String, accessToken: String, refreshToken: String) {
        self.clientId = clientId
        signedIn = true
        KeychainStore.save(accessToken, account: "access")
        KeychainStore.save(refreshToken, account: "refresh")
        Task { await refreshFromBackendIfPossible() }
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
            guard let token = KeychainStore.read(account: "access") else { return }
            do {
                try await BackendClient.shared.flush(ops: engine.pendingOps, accessToken: token)
                engine.markSynced()
                syncStatus = .synced
                persist()
            } catch {
                syncStatus = .pendingSync
            }
        }
    }

    private func nextDay(in program: SavedProgram) -> ProgramDay? {
        let done = Set(history.filter { $0.programId == program.id }.map(\.dayId))
        return program.programDays.first { !$0.suggested && !done.contains($0.id) }
            ?? program.programDays.first { !$0.suggested }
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

    private func persist() {
        syncStatus = engine.syncStatus
        if let data = try? JSONEncoder().encode(engine.snapshot()) {
            UserDefaults.standard.set(data, forKey: snapshotKey)
        }
    }

    private func persistPrograms() {
        if let data = try? JSONEncoder().encode(programs) {
            UserDefaults.standard.set(data, forKey: programKey)
        }
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: programKey + ".history")
        }
    }

    private func restoreLocal() {
        if let data = UserDefaults.standard.data(forKey: programKey),
           let saved = try? JSONDecoder().decode([SavedProgram].self, from: data) {
            programs = saved
        }
        if let data = UserDefaults.standard.data(forKey: programKey + ".history"),
           let saved = try? JSONDecoder().decode([WorkoutLogEntry].self, from: data) {
            history = saved
        }
        if let data = UserDefaults.standard.data(forKey: snapshotKey),
           let snap = try? JSONDecoder().decode(SessionSnapshot.self, from: data),
           snap.phase != .idle, snap.phase != .summary {
            engine.restore(snap)
            signedIn = true
            clientId = snap.clientId
        }
        if KeychainStore.read(account: "access") != nil {
            signedIn = true
        }
    }

    private func applyLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-SAMPLE_DATA") { sampleData = true }
        if let idx = args.firstIndex(of: "-screenshot"), args.indices.contains(idx + 1) {
            screenshotScene = args[idx + 1]
            sampleData = true
        }
    }

    private func applyScreenshotScene() {
        guard let scene = screenshotScene else { return }
        loadSample()
        switch scene {
        case "home":
            break
        case "resume":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.editReps(10)
            engine.editWeightLbs(35)
            _ = engine.logSet()
            engine.parkForHome()
        case "choose":
            chooseDay = true
        case "exercise":
            start(program: SampleData.program, day: SampleData.pushDay)
        case "edit-weight":
            start(program: SampleData.program, day: SampleData.pushDay)
            beginEdit("weight")
            crownValue = 35
        case "superset":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.swipeToExercise(1)
        case "unilateral-first":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.swipeToExercise(2)
        case "unilateral-other":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.swipeToExercise(2)
            engine.editReps(12)
            engine.editWeightLbs(15)
            _ = engine.logSet()
        case "rest":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.editReps(10)
            engine.editWeightLbs(35)
            _ = engine.logSet()
        case "metrics":
            start(program: SampleData.program, day: SampleData.pushDay)
            showMetrics = true
            heartRate = 128
            calories = 86
            engine.tick(seconds: 754)
        case "pause":
            start(program: SampleData.program, day: SampleData.pushDay)
            pause()
        case "finish":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.editReps(10)
            engine.editWeightLbs(35)
            _ = engine.logSet()
            engine.requestFinish()
        case "summary":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.editReps(10)
            engine.editWeightLbs(35)
            _ = engine.logSet()
            heartRate = 132
            calories = 94
            confirmFinish(early: true)
        case "sync-local":
            start(program: SampleData.program, day: SampleData.pushDay)
            syncStatus = .savedLocally
        case "sync-pending":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.editReps(10)
            engine.editWeightLbs(35)
            _ = engine.logSet()
            syncStatus = .pendingSync
        case "sync-synced":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.markSynced()
            syncStatus = .synced
        case "handoff":
            start(program: SampleData.program, day: SampleData.pushDay)
        case "tip-home":
            tips.resetAll()
            tips.replay(.homeStart)
        case "tip-swipe":
            start(program: SampleData.program, day: SampleData.pushDay)
            tips.replay(.swipeExercises)
        case "tip-crown":
            start(program: SampleData.program, day: SampleData.pushDay)
            beginEdit("reps")
            tips.replay(.crownReps)
        case "tip-hold":
            start(program: SampleData.program, day: SampleData.pushDay)
            tips.replay(.holdHistory)
        case "tip-log":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.editReps(10)
            engine.editWeightLbs(35)
            tips.replay(.logSet)
        case "tip-rest":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.editReps(10)
            engine.editWeightLbs(35)
            _ = engine.logSet()
            tips.replay(.restAlert)
        case "tip-superset":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.swipeToExercise(1)
            tips.replay(.supersetCrown)
        case "tip-metrics":
            start(program: SampleData.program, day: SampleData.pushDay)
            tips.replay(.metricsSwipe)
        case "tip-offline":
            start(program: SampleData.program, day: SampleData.pushDay)
            offline = true
            syncStatus = .savedLocally
            tips.replay(.offline)
        case "tip-synced":
            start(program: SampleData.program, day: SampleData.pushDay)
            engine.editReps(10)
            engine.editWeightLbs(35)
            _ = engine.logSet()
            confirmFinish(early: true)
            syncStatus = .synced
            tips.replay(.synced)
        case "help":
            showHelp = true
        default:
            break
        }
        objectWillChange.send()
    }

    private func haptic(_ type: WKHapticType) {
        WKInterfaceDevice.current().play(type)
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
