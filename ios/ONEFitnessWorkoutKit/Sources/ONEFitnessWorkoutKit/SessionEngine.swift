import Foundation

/// In-the-moment workout state. Logging never happens until Log Set.
public final class SessionEngine: @unchecked Sendable {
    public private(set) var phase: WorkoutPhase = .idle
    public private(set) var attempt: WorkoutAttempt?

    /// Server aliased an offline id onto the canonical attempt. Keep local sets.
    public func adoptCanonicalAttempt(_ canonicalId: String) {
        guard var current = attempt, !canonicalId.isEmpty, current.id != canonicalId else { return }
        current.id = canonicalId
        attempt = current
        for index in pendingOps.indices {
            pendingOps[index].attemptId = canonicalId
        }
    }
    public private(set) var program: SavedProgram?
    public private(set) var day: ProgramDay?
    public private(set) var exerciseIndex: Int = 0
    public private(set) var setNum: Int = 1
    public private(set) var side: Side = .first
    public private(set) var drafts: [String: SetDraft] = [:]
    public private(set) var logged: [String: [Int: LoggedSet]] = [:]
    public private(set) var history: [WorkoutLogEntry] = []
    public private(set) var restRemaining: Int?
    public private(set) var restTotal: Int?
    public private(set) var restRunning: Bool = false
    public private(set) var restEndsAt: Date?
    public private(set) var elapsedSeconds: Int = 0
    public private(set) var elapsedAnchor: Date?
    public private(set) var pausedAccumulated: Int = 0
    public private(set) var lastUndo: UndoSnapshot?
    public private(set) var syncStatus: SyncStatus = .savedLocally
    public private(set) var pendingOps: [OutboxOp] = []
    public private(set) var issuedRevision = 0
    public private(set) var revisionHighWater: [String: Int] = [:]
    private var remoteStamps: [String: Date] = [:]
    private var localStamps: [String: Date] = [:]
    public private(set) var healthKitSavedAttemptIds: Set<String> = []
    public private(set) var finishedEntry: WorkoutLogEntry?
    public private(set) var crownPreviewPartner: Bool = false
    /// True while a logged set is open for Re-Log Set. Rest keeps running underneath.
    public private(set) var reviewingLoggedSet: Bool = false
    /// True while the screen is on a set behind the live set.
    public private(set) var awayFromLive: Bool = false
    public private(set) var lastLoggedExerciseIndex: Int?
    public private(set) var lastLoggedSetNum: Int?
    private var liveExerciseIndex: Int = 0
    private var liveSetNum: Int = 1
    private var liveSide: Side = .first
    public var prefs: WeightLoggingPrefs = WeightLoggingPrefs()
    public var clientId: String = ""
    public var logDate: String = WorkoutRules.ymd()

    public struct UndoSnapshot: Equatable, Sendable {
        public var exerciseId: String
        public var setNum: Int
        public var previous: LoggedSet?
        public var drafts: [String: SetDraft]
        public var exerciseIndex: Int
        public var currentSet: Int
        public var side: Side
    }

    public init() {}

    public var exercises: [ExercisePrescription] { day?.exercises ?? [] }

    public var currentExercise: ExercisePrescription? {
        guard exercises.indices.contains(exerciseIndex) else { return nil }
        return exercises[exerciseIndex]
    }

    public var displayedExerciseIndex: Int {
        if crownPreviewPartner, let partner = partnerIndex, exercises.indices.contains(partner) {
            return partner
        }
        return exerciseIndex
    }

    public var displayedExercise: ExercisePrescription? {
        guard exercises.indices.contains(displayedExerciseIndex) else { return currentExercise }
        return exercises[displayedExerciseIndex]
    }

    public var partnerIndex: Int? {
        WorkoutRules.supersetPosition(exercises: exercises, index: exerciseIndex)?.partnerIndex
    }

    public var supersetLabel: String? {
        guard let pos = WorkoutRules.supersetPosition(exercises: exercises, index: displayedExerciseIndex) else {
            return nil
        }
        return "SUPERSET · \(pos.letter) of \(Self.letter(pos.count))"
    }

    public var superSetCrownLabel: String? {
        guard WorkoutRules.supersetPosition(exercises: exercises, index: exerciseIndex) != nil else {
            return nil
        }
        return "SUPER\nSET"
    }

    public func start(
        program: SavedProgram,
        day: ProgramDay,
        attempt: WorkoutAttempt,
        history: [WorkoutLogEntry],
        clientId: String
    ) {
        self.program = program
        self.day = day
        self.attempt = attempt
        self.history = history
        self.clientId = clientId
        self.logged = [:]
        self.drafts = [:]
        self.elapsedSeconds = 0
        self.elapsedAnchor = Date()
        self.pausedAccumulated = 0
        self.restRemaining = nil
        self.restRunning = false
        self.restEndsAt = nil
        self.lastUndo = nil
        self.finishedEntry = nil
        self.phase = .active
        self.syncStatus = .savedLocally
        self.remoteStamps = [:]
        self.localStamps = [:]
        self.reviewingLoggedSet = false
        self.awayFromLive = false
        self.lastLoggedExerciseIndex = nil
        self.lastLoggedSetNum = nil
        self.exerciseIndex = WorkoutRules.firstUnfinishedExerciseIndex(exercises: day.exercises, logged: logged)
        openCurrentExerciseAtNextUnfinishedSet()
    }

    public func resumeExisting() {
        guard day != nil, attempt != nil else { return }
        if phase == .paused { phase = .active }
        if phase == .idle { phase = .active }
    }

    /// Fill library equipment onto the open workout without resetting sets.
    public func applyLibrary(_ library: ExerciseLibrary) {
        if var current = day {
            current = library.applying(to: current)
            day = current
        }
        if var current = program {
            current = library.applying(to: current)
            program = current
        }
    }

    /// Keep the open attempt so the home screen can offer Resume Workout.
    public func parkForHome() {
        guard day != nil, attempt != nil else { return }
        if phase == .active || phase == .paused { phase = .idle }
    }

    /// Restore a previously saved local session after close, crash, or restart.
    public func restore(_ snapshot: SessionSnapshot) {
        program = snapshot.program
        day = snapshot.day
        attempt = snapshot.attempt
        history = snapshot.history
        clientId = snapshot.clientId
        logged = snapshot.loggedSets()
        drafts = snapshot.drafts
        exerciseIndex = snapshot.exerciseIndex
        setNum = snapshot.setNum
        side = snapshot.side
        elapsedSeconds = snapshot.elapsedSeconds
        elapsedAnchor = snapshot.elapsedAnchor
        restRemaining = snapshot.restRemaining
        restTotal = snapshot.restTotal
        restRunning = snapshot.restRunning
        restEndsAt = snapshot.restEndsAt
        catchUpTimers(now: Date())
        pendingOps = snapshot.pendingOps
        issuedRevision = snapshot.issuedRevision ?? pendingOps.map(\.revision).max() ?? 0
        revisionHighWater = snapshot.revisionHighWater ?? [:]
        remoteStamps = snapshot.remoteStamps ?? [:]
        localStamps = snapshot.localStamps ?? [:]
        healthKitSavedAttemptIds = Set(snapshot.healthKitSavedAttemptIds)
        phase = snapshot.phase == .idle ? .active : snapshot.phase
        logDate = snapshot.logDate
        prefs = snapshot.prefs
        reviewingLoggedSet = snapshot.reviewingLoggedSet ?? false
        awayFromLive = snapshot.awayFromLive ?? reviewingLoggedSet
        lastLoggedExerciseIndex = snapshot.lastLoggedExerciseIndex
        lastLoggedSetNum = snapshot.lastLoggedSetNum
        liveExerciseIndex = snapshot.liveExerciseIndex ?? exerciseIndex
        liveSetNum = snapshot.liveSetNum ?? setNum
        liveSide = snapshot.liveSide ?? side
        syncStatus = pendingOps.isEmpty ? .savedLocally : .pendingSync
    }

    public func snapshot() -> SessionSnapshot {
        SessionSnapshot(
            program: program,
            day: day,
            attempt: attempt,
            history: history,
            clientId: clientId,
            logged: logged.mapValues { dict in
                Dictionary(uniqueKeysWithValues: dict.map { (String($0.key), $0.value) })
            },
            drafts: drafts,
            exerciseIndex: exerciseIndex,
            setNum: setNum,
            side: side,
            elapsedSeconds: elapsedSeconds,
            elapsedAnchor: elapsedAnchor,
            restRemaining: restRemaining,
            restTotal: restTotal,
            restRunning: restRunning,
            restEndsAt: restEndsAt,
            pendingOps: pendingOps,
            issuedRevision: issuedRevision,
            revisionHighWater: revisionHighWater,
            remoteStamps: remoteStamps,
            localStamps: localStamps,
            healthKitSavedAttemptIds: Array(healthKitSavedAttemptIds),
            phase: phase,
            logDate: logDate,
            prefs: prefs,
            reviewingLoggedSet: reviewingLoggedSet,
            awayFromLive: awayFromLive,
            lastLoggedExerciseIndex: lastLoggedExerciseIndex,
            lastLoggedSetNum: lastLoggedSetNum,
            liveExerciseIndex: liveExerciseIndex,
            liveSetNum: liveSetNum,
            liveSide: liveSide
        )
    }

    public func swipeToExercise(_ index: Int) {
        guard exercises.indices.contains(index) else { return }
        discardUnsavedPastEdits()
        reviewingLoggedSet = false
        awayFromLive = false
        exerciseIndex = index
        crownPreviewPartner = false
        openCurrentExerciseAtNextUnfinishedSet()
        // Skipping by swiping does not mark the exercise complete.
        // Rest continues if it was already running.
    }

    /// Horizontal swipe. Vertical stays metrics.
    /// Back steps one set at a time, including into the previous exercise's last set.
    /// Forward from a past set steps one set at a time back toward the live set.
    /// Forward from the live set still moves to the next exercise.
    public func swipeBy(_ delta: Int) {
        guard phase == .active, delta != 0 else { return }
        crownPreviewPartner = false
        if awayFromLive {
            discardUnsavedPastEdits()
            movePast(by: delta)
            return
        }
        if delta < 0 {
            guard let target = adjacentSet(from: SetCursor(exerciseIndex: exerciseIndex, setNum: setNum), delta: -1) else { return }
            liveExerciseIndex = exerciseIndex
            liveSetNum = setNum
            liveSide = side
            showPastSet(target)
            return
        }
        swipeToExercise(exerciseIndex + 1)
    }

    public var currentSetIsCompleted: Bool {
        guard let exercise = currentExercise else { return false }
        return logged[exercise.id]?[setNum]?.completed == true
    }

    /// True when the open logged set's draft no longer matches what was saved.
    /// Re-Log Set is offered only in that case.
    public var reviewValuesDifferFromLogged: Bool {
        guard reviewingLoggedSet, let exercise = currentExercise,
              let set = logged[exercise.id]?[setNum] else { return false }
        let draft = currentDraft()
        if exercise.isUnilateral {
            let loggedReps = side == .other ? set.otherSideReps : (set.firstSideReps ?? set.completedReps)
            let loggedWeight = side == .other ? set.otherSideWeight : (set.firstSideWeight ?? set.completedWeight)
            let loggedTime = side == .other ? (set.otherSideTime ?? set.completedTime) : (set.firstSideTime ?? set.completedTime)
            return draft.reps != loggedReps
                || draft.weightLbs != loggedWeight
                || draft.time != loggedTime
                || draft.distance != set.completedDistance
        }
        return draft.reps != set.completedReps
            || draft.weightLbs != set.completedWeight
            || draft.time != set.completedTime
            || draft.distance != set.completedDistance
    }

    /// Rest stays visible only on the live screen. A past set covers it
    /// without stopping the countdown.
    public var showsRestScreen: Bool {
        !awayFromLive && (restRunning || (restRemaining ?? 0) > 0)
    }

    public func setCrownPreview(_ preview: Bool) {
        crownPreviewPartner = preview && partnerIndex != nil
    }

    /// The exercise on screen is the one Log Set and Crown edits apply to.
    public func focusDisplayedExercise() {
        guard crownPreviewPartner, let partner = partnerIndex else {
            crownPreviewPartner = false
            return
        }
        swipeToExercise(partner)
    }

    public func openCompletedSet(_ number: Int) {
        guard phase == .active, let exercise = currentExercise else { return }
        guard number >= 1 && number <= exercise.prescribedSets else { return }
        guard logged[exercise.id]?[number]?.completed == true else { return }
        discardUnsavedPastEdits()
        if !awayFromLive {
            liveExerciseIndex = exerciseIndex
            liveSetNum = setNum
            liveSide = side
        }
        showPastSet(SetCursor(exerciseIndex: exerciseIndex, setNum: number))
    }

    public func editReps(_ value: Int?) {
        mutateDraft { $0.reps = value }
    }

    public func editWeightLbs(_ value: Double?) {
        mutateDraft { $0.weightLbs = value }
    }

    public func editTime(_ value: String?) {
        mutateDraft { $0.time = value }
    }

    public func editDistance(_ value: String?) {
        mutateDraft { $0.distance = value }
    }

    /// Long-press recall. Set 1 uses last completed workout. Later sets use
    /// the previous completed set of the current exercise. Empty history
    /// leaves the field unfilled.
    @discardableResult
    public func recall(field: String) -> Bool {
        guard let exercise = currentExercise else { return false }
        let recalled: LastPerformance?
        if setNum <= 1 {
            recalled = WorkoutRules.previousPerformance(
                logs: history,
                exercise: exercise,
                setNum: 1,
                dayId: day?.id
            )
        } else if let previous = logged[exercise.id]?[setNum - 1], previous.completed {
            recalled = LastPerformance(
                reps: previous.completedReps,
                weight: previous.completedWeight,
                time: previous.completedTime,
                distance: previous.completedDistance
            )
        } else {
            recalled = nil
        }
        guard let recalled else { return false }
        switch field {
        case "reps":
            guard let reps = recalled.reps else { return false }
            editReps(reps)
        case "weight":
            guard let weight = recalled.weight else { return false }
            if WorkoutRules.showsAssistBox(exercise) {
                guard weight >= 0 else { return false }
            } else {
                guard weight > 0 else { return false }
            }
            editWeightLbs(weight)
        case "time":
            guard WorkoutRules.hasPositiveMeasure(recalled.time) else { return false }
            editTime(recalled.time)
        case "distance":
            guard WorkoutRules.hasPositiveMeasure(recalled.distance) else { return false }
            editDistance(recalled.distance)
        default:
            return false
        }
        return true
    }

    public func placeholderReps() -> Int? {
        guard let exercise = displayedExercise ?? currentExercise else { return nil }
        if let draft = currentDraft().reps { return draft }
        let number = displayedSetNum(for: exercise)
        if number <= 1 {
            return WorkoutRules.previousPerformance(
                logs: history,
                exercise: exercise,
                setNum: 1,
                dayId: day?.id
            )?.reps ?? (exercise.reps > 0 ? exercise.reps : nil)
        }
        return logged[exercise.id]?[number - 1]?.completedReps ?? (exercise.reps > 0 ? exercise.reps : nil)
    }

    public func placeholderWeightLbs() -> Double? {
        guard let exercise = displayedExercise ?? currentExercise else { return nil }
        if let draft = currentDraft().weightLbs { return draft }
        let setNum = displayedSetNum(for: exercise)
        let assist = WorkoutRules.showsAssistBox(exercise)
        if setNum <= 1 {
            if let last = WorkoutRules.previousPerformance(
                logs: history,
                exercise: exercise,
                setNum: 1,
                dayId: day?.id
            )?.weight, assist ? last >= 0 : last > 0 {
                return last
            }
            return assist ? WorkoutRules.parseAssistTarget(exercise.weight) : WorkoutRules.parseTargetWeight(exercise.weight)
        }
        if let previous = logged[exercise.id]?[setNum - 1]?.completedWeight, assist ? previous >= 0 : previous > 0 {
            return previous
        }
        if let last = WorkoutRules.previousPerformance(
            logs: history,
            exercise: exercise,
            setNum: setNum,
            dayId: day?.id
        )?.weight, assist ? last >= 0 : last > 0 {
            return last
        }
        return assist ? WorkoutRules.parseAssistTarget(exercise.weight) : WorkoutRules.parseTargetWeight(exercise.weight)
    }

    /// Confirms the current draft. Placeholders are not logged until this call.
    @discardableResult
    public func logSet(now: Date = Date()) -> Bool {
        focusDisplayedExercise()
        guard phase == .active, let exercise = currentExercise, let attempt else { return false }
        if currentSetIsCompleted {
            return relogCurrentSet(now: now)
        }
        var draft = currentDraft()
        // Confirm typed values only. Placeholders stay placeholders.
        let kind = WorkoutRules.logKind(exercise)
        if exercise.isUnilateral {
            return logUnilateral(exercise: exercise, kind: kind, draft: draft, attempt: attempt, now: now)
        }
        guard WorkoutRules.setIsValidCompletion(
            kind: kind,
            reps: draft.reps,
            weight: draft.weightLbs,
            time: draft.time,
            distance: draft.distance,
            roundsCompleted: kind == .boxing ? draft.reps : nil,
            requiresWeight: WorkoutRules.requiresWeight(exercise),
            requiresAssist: WorkoutRules.showsAssistBox(exercise)
        ) else {
            return false
        }
        draft.confirmed = true
        drafts[draftKey(exercise.id, setNum, nil)] = draft
        let previous = logged[exercise.id]?[setNum]
        lastUndo = UndoSnapshot(
            exerciseId: exercise.id,
            setNum: setNum,
            previous: previous,
            drafts: drafts,
            exerciseIndex: exerciseIndex,
            currentSet: setNum,
            side: side
        )
        var set = LoggedSet(
            setNum: setNum,
            targetReps: exercise.reps,
            completedReps: draft.reps,
            completedWeight: draft.weightLbs,
            completedTime: draft.time,
            completedDistance: draft.distance,
            completed: true,
            setLoggedAt: WatchTimestamp.string(from: now)
        )
        if kind == .boxing {
            set.completedReps = draft.reps ?? 1
        }
        stampLoggedFields(&set, previous: previous, now: now)
        store(exerciseId: exercise.id, set: set)
        enqueue(exercise: exercise, set: set, previous: previous, attempt: attempt, now: now)
        lastLoggedExerciseIndex = exerciseIndex
        lastLoggedSetNum = setNum
        advanceAfterLoggedSet(exercise: exercise)
        return true
    }

    /// Updates the logged set already on screen. Same set record, no new rest.
    @discardableResult
    private func relogCurrentSet(now: Date) -> Bool {
        guard phase == .active, let exercise = currentExercise, let attempt else { return false }
        // Unchanged values stay logged. Do not write the set or enqueue an edit.
        if reviewingLoggedSet && !reviewValuesDifferFromLogged { return false }
        var draft = currentDraft()
        let kind = WorkoutRules.logKind(exercise)
        guard WorkoutRules.setIsValidCompletion(
            kind: kind,
            reps: draft.reps,
            weight: draft.weightLbs,
            time: draft.time,
            distance: draft.distance,
            roundsCompleted: kind == .boxing ? draft.reps : nil,
            requiresWeight: WorkoutRules.requiresWeight(exercise),
            requiresAssist: WorkoutRules.showsAssistBox(exercise)
        ) else {
            return false
        }
        draft.confirmed = true
        drafts[draftKey(exercise.id, setNum, exercise.isUnilateral ? side : nil)] = draft
        let previous = logged[exercise.id]?[setNum]
        var set = previous ?? LoggedSet(setNum: setNum, targetReps: exercise.reps)
        set.setNum = setNum
        if exercise.isUnilateral {
            if side == .first {
                set.firstSideReps = draft.reps
                set.firstSideWeight = draft.weightLbs
                set.firstSideTime = draft.time
                set.completed = true
                store(exerciseId: exercise.id, set: set)
                side = .other
                seedReviewDraft(exercise: exercise, setNum: setNum)
                return true
            }
            set.otherSideReps = draft.reps
            set.otherSideWeight = draft.weightLbs
            set.otherSideTime = draft.time
            set.completedReps = draft.reps
            set.completedWeight = draft.weightLbs ?? set.firstSideWeight
            set.completedTime = draft.time ?? set.firstSideTime
            set.completedDistance = draft.distance
            set.completed = true
            set.setLoggedAt = WatchTimestamp.string(from: now)
        } else {
            set.completedReps = draft.reps
            set.completedWeight = draft.weightLbs
            set.completedTime = draft.time
            set.completedDistance = draft.distance
            set.completed = true
            set.setLoggedAt = WatchTimestamp.string(from: now)
            if kind == .boxing {
                set.completedReps = draft.reps ?? previous?.completedReps ?? 1
            }
        }
        lastUndo = UndoSnapshot(
            exerciseId: exercise.id,
            setNum: setNum,
            previous: previous,
            drafts: drafts,
            exerciseIndex: exerciseIndex,
            currentSet: setNum,
            side: side
        )
        stampLoggedFields(&set, previous: previous, now: now)
        store(exerciseId: exercise.id, set: set)
        enqueue(exercise: exercise, set: set, previous: previous, attempt: attempt, now: now)
        if reviewingLoggedSet {
            endReview()
        }
        return true
    }

    private struct SetCursor: Equatable {
        var exerciseIndex: Int
        var setNum: Int
    }

    private func setSequence() -> [SetCursor] {
        var trail: [SetCursor] = []
        for (index, exercise) in exercises.enumerated() {
            let count = exercise.prescribedSets
            guard count > 0 else { continue }
            for number in 1...count {
                trail.append(SetCursor(exerciseIndex: index, setNum: number))
            }
        }
        return trail
    }

    private func adjacentSet(from cursor: SetCursor, delta: Int) -> SetCursor? {
        let trail = setSequence()
        guard let index = trail.firstIndex(of: cursor) else { return nil }
        let next = index + delta
        guard trail.indices.contains(next) else { return nil }
        return trail[next]
    }

    private func showPastSet(_ cursor: SetCursor) {
        guard exercises.indices.contains(cursor.exerciseIndex) else { return }
        let exercise = exercises[cursor.exerciseIndex]
        guard cursor.setNum >= 1, cursor.setNum <= exercise.prescribedSets else { return }
        awayFromLive = true
        crownPreviewPartner = false
        exerciseIndex = cursor.exerciseIndex
        setNum = cursor.setNum
        side = .first
        if logged[exercise.id]?[cursor.setNum]?.completed == true {
            reviewingLoggedSet = true
            seedReviewDraft(exercise: exercise, setNum: cursor.setNum)
        } else {
            reviewingLoggedSet = false
            seedDraftFromLoggedIfNeeded()
        }
    }

    private func movePast(by delta: Int) {
        let current = SetCursor(exerciseIndex: exerciseIndex, setNum: setNum)
        guard let target = adjacentSet(from: current, delta: delta) else { return }
        let live = SetCursor(exerciseIndex: liveExerciseIndex, setNum: liveSetNum)
        if target == live {
            endReview()
            return
        }
        showPastSet(target)
    }

    /// Leaving a past set without Re-Log Set drops crown edits. The logged
    /// record and the outbox stay unchanged.
    private func discardUnsavedPastEdits() {
        guard awayFromLive, let exercise = currentExercise else { return }
        if exercise.isUnilateral {
            drafts[draftKey(exercise.id, setNum, .first)] = nil
            drafts[draftKey(exercise.id, setNum, .other)] = nil
        } else {
            drafts[draftKey(exercise.id, setNum, nil)] = nil
        }
        if logged[exercise.id]?[setNum]?.completed == true {
            seedReviewDraft(exercise: exercise, setNum: setNum)
        }
    }

    private func seedReviewDraft(exercise: ExercisePrescription, setNum: Int) {
        guard let set = logged[exercise.id]?[setNum] else { return }
        let key = draftKey(exercise.id, setNum, exercise.isUnilateral ? side : nil)
        drafts[key] = SetDraft(
            reps: side == .other ? set.otherSideReps : (set.firstSideReps ?? set.completedReps),
            weightLbs: side == .other ? set.otherSideWeight : (set.firstSideWeight ?? set.completedWeight),
            time: side == .other ? (set.otherSideTime ?? set.completedTime) : (set.firstSideTime ?? set.completedTime),
            distance: set.completedDistance,
            confirmed: true
        )
    }

    private func endReview() {
        reviewingLoggedSet = false
        awayFromLive = false
        exerciseIndex = liveExerciseIndex
        setNum = liveSetNum
        side = liveSide
        crownPreviewPartner = false
        if !currentSetIsCompleted {
            seedDraftFromLoggedIfNeeded()
        }
    }

    public func undoLastSet(now: Date = Date()) {
        guard let undo = lastUndo else { return }
        if let previous = undo.previous {
            store(exerciseId: undo.exerciseId, set: previous)
        } else {
            var cleared = LoggedSet(setNum: undo.setNum, completed: false, setLoggedAt: WatchTimestamp.string(from: now))
            cleared.clearedFields = ["completedReps", "completedWeight", "completedTime", "completedDistance"]
            cleared.repsAt = cleared.setLoggedAt
            cleared.weightAt = cleared.setLoggedAt
            cleared.timeAt = cleared.setLoggedAt
            cleared.distanceAt = cleared.setLoggedAt
            logged[undo.exerciseId]?[undo.setNum] = cleared
        }
        if let exercise = exercises.first(where: { $0.id == undo.exerciseId }), let attempt {
            localStamps["\(exercise.id)|\(undo.setNum)|reps"] = now
            localStamps["\(exercise.id)|\(undo.setNum)|weight"] = now
            localStamps["\(exercise.id)|\(undo.setNum)|time"] = now
            localStamps["\(exercise.id)|\(undo.setNum)|distance"] = now
            let restored = undo.previous
            queue(OutboxOp(
                clientId: clientId,
                date: logDate,
                dayId: day?.id ?? "",
                programId: program?.id ?? "",
                exerciseId: exercise.id,
                setNum: undo.setNum,
                field: "reps",
                value: restored?.completedReps.map(Double.init),
                at: now,
                attemptId: attempt.id
            ))
            queue(OutboxOp(
                clientId: clientId,
                date: logDate,
                dayId: day?.id ?? "",
                programId: program?.id ?? "",
                exerciseId: exercise.id,
                setNum: undo.setNum,
                field: "weight",
                value: restored?.completedWeight,
                at: now,
                attemptId: attempt.id
            ))
            queue(OutboxOp(
                clientId: clientId,
                date: logDate,
                dayId: day?.id ?? "",
                programId: program?.id ?? "",
                exerciseId: exercise.id,
                setNum: undo.setNum,
                field: "time",
                value: restored?.completedTime.flatMap { WorkoutRules.parseRestSeconds($0).map(Double.init) },
                at: now,
                attemptId: attempt.id,
                text: restored?.completedTime
            ))
            queue(OutboxOp(
                clientId: clientId,
                date: logDate,
                dayId: day?.id ?? "",
                programId: program?.id ?? "",
                exerciseId: exercise.id,
                setNum: undo.setNum,
                field: "distance",
                value: nil,
                at: now,
                attemptId: attempt.id,
                text: restored?.completedDistance
            ))
            syncStatus = .pendingSync
        }
        drafts = undo.drafts
        exerciseIndex = undo.exerciseIndex
        setNum = undo.currentSet
        side = undo.side
        lastUndo = nil
        restRemaining = nil
        restRunning = false
        syncStatus = pendingOps.isEmpty ? .savedLocally : .pendingSync
    }

    public func skipRest() {
        restRemaining = nil
        restRunning = false
        restEndsAt = nil
    }

    /// Rest and elapsed time follow the wall clock so wrist-down and a
    /// suspended app do not freeze the countdown.
    public func tick(seconds: Int = 1, now: Date = Date()) {
        if seconds != 1 {
            if phase == .active { elapsedSeconds += seconds }
            guard restRunning, var remaining = restRemaining else { return }
            remaining -= seconds
            if remaining <= 0 {
                restRemaining = 0
                restRunning = false
                restEndsAt = nil
            } else {
                restRemaining = remaining
                restEndsAt = now.addingTimeInterval(TimeInterval(remaining))
            }
            return
        }
        catchUpTimers(now: now)
    }

    public func catchUpTimers(now: Date = Date()) {
        if phase == .active {
            if elapsedAnchor == nil { elapsedAnchor = now.addingTimeInterval(TimeInterval(-elapsedSeconds)) }
            if let elapsedAnchor {
                elapsedSeconds = max(elapsedSeconds, Int(now.timeIntervalSince(elapsedAnchor)))
            }
        }
        guard restRunning, let restEndsAt else { return }
        let remaining = Int(ceil(restEndsAt.timeIntervalSince(now)))
        if remaining <= 0 {
            restRemaining = 0
            restRunning = false
            self.restEndsAt = nil
        } else {
            restRemaining = remaining
        }
    }

    public func pause(now: Date = Date()) {
        guard phase == .active else { return }
        catchUpTimers(now: now)
        phase = .paused
        elapsedAnchor = nil
    }

    public func resume(now: Date = Date()) {
        guard phase == .paused else { return }
        phase = .active
        elapsedAnchor = now.addingTimeInterval(TimeInterval(-elapsedSeconds))
        catchUpTimers(now: now)
    }

    public func requestFinish() {
        guard phase == .active || phase == .paused else { return }
        phase = .finishing
    }

    public func cancelFinish() {
        if phase == .finishing { phase = .active }
    }

    public func finish(early: Bool, heartRate: Int?, calories: Int?, now: Date = Date()) -> WorkoutLogEntry? {
        guard let program, let day, let attempt else { return nil }
        let entry = buildLog(incomplete: early || !allPrescribedSetsComplete(), heartRate: heartRate, calories: calories, now: now)
        guard WorkoutRules.workoutLogHasCompletedWork(entry) else { return nil }
        finishedEntry = entry
        phase = .summary
        restRunning = false
        restRemaining = nil
        _ = program
        _ = day
        _ = attempt
        return entry
    }

    public func markSynced(sent: [OutboxOp]? = nil) {
        if let sent {
            pendingOps.removeAll { current in
                sent.contains { submitted in
                    WorkoutRules.sameOperation(current, submitted)
                        || (WorkoutRules.fieldKey(current) == WorkoutRules.fieldKey(submitted)
                            && current.revision == submitted.revision)
                }
            }
        } else {
            pendingOps.removeAll()
        }
        syncStatus = pendingOps.isEmpty ? .synced : .pendingSync
    }

    /// Drop engine ops the durable queue already acknowledged or no longer holds.
    public func dropAcknowledged(against queue: OutboxQueue) {
        pendingOps.removeAll { op in
            let stillQueued = queue.ops.contains { WorkoutRules.sameOperation($0, op) || WorkoutRules.fieldKey($0) == WorkoutRules.fieldKey(op) }
            if stillQueued { return false }
            let rejected = queue.deadLetters.contains { letter in
                guard let rejected = letter.op else { return false }
                return WorkoutRules.sameOperation(rejected, op)
            }
            if rejected { return true }
            let key = WorkoutRules.fieldKey(op)
            return op.revision > 0 && op.revision <= (queue.revisionHighWater[key] ?? 0)
        }
        syncStatus = pendingOps.isEmpty ? syncStatus : .pendingSync
    }

    public func dropRejected(_ rejected: [OutboxOp]) {
        pendingOps.removeAll { current in
            rejected.contains { WorkoutRules.sameOperation(current, $0) }
        }
        syncStatus = pendingOps.isEmpty ? .savedLocally : .pendingSync
    }

    private func queue(_ op: OutboxOp) {
        var fresh = op
        fresh.opId = ""
        fresh.revision = 0
        pendingOps = WorkoutRules.queueLiveLogOp(pendingOps, fresh, issued: &issuedRevision, highWater: &revisionHighWater)
    }

    public func markPending() {
        syncStatus = pendingOps.isEmpty ? .savedLocally : .pendingSync
    }

    public func jumpToFirstUnfinished() {
        discardUnsavedPastEdits()
        reviewingLoggedSet = false
        awayFromLive = false
        exerciseIndex = WorkoutRules.firstUnfinishedExerciseIndex(exercises: exercises, logged: logged)
        openCurrentExerciseAtNextUnfinishedSet()
    }

    public func applyAuthoritative(row: LiveSetRow, exerciseId: String, submitted: OutboxOp? = nil, applied: Bool? = nil) {
        let conflict = (applied ?? row.applied) == false
        if let at = row.repsAt {
            applyAuthoritativeField(
                exerciseId: exerciseId, setNum: row.setNum, field: "reps",
                number: row.repsCleared ? nil : row.reps, text: nil, at: at,
                submitted: submitted, conflict: conflict
            )
        }
        if let at = row.weightAt {
            applyAuthoritativeField(
                exerciseId: exerciseId, setNum: row.setNum, field: "weight",
                number: row.weightCleared ? nil : row.weight, text: nil, at: at,
                submitted: submitted, conflict: conflict
            )
        }
        if let at = row.timeAt {
            applyAuthoritativeField(
                exerciseId: exerciseId, setNum: row.setNum, field: "time",
                number: nil, text: row.timeCleared ? nil : row.timeText, at: at,
                submitted: submitted, conflict: conflict
            )
        }
        if let at = row.distanceAt {
            applyAuthoritativeField(
                exerciseId: exerciseId, setNum: row.setNum, field: "distance",
                number: nil, text: row.distanceCleared ? nil : row.distanceText, at: at,
                submitted: submitted, conflict: conflict
            )
        }
    }

    private func applyAuthoritativeField(
        exerciseId: String,
        setNum: Int,
        field: String,
        number: Double?,
        text: String?,
        at: Date,
        submitted: OutboxOp?,
        conflict: Bool
    ) {
        let stampKey = "\(exerciseId)|\(setNum)|\(field)"
        let newerPending = pendingOps.contains { op in
            guard op.exerciseId == exerciseId, op.setNum == setNum, op.field == field else { return false }
            if let submitted { return op.at > submitted.at }
            return op.at > at
        }
        if newerPending { return }
        if let local = localStamps[stampKey] {
            if let submitted, local > submitted.at { return }
            if submitted == nil, local > at { return }
            if at > local {
                let explicitConflict = conflict && submitted?.field == field
                if let remote = remoteStamps[stampKey], at <= remote, !explicitConflict { return }
                applyRemoteValue(exerciseId: exerciseId, setNum: setNum, field: field, number: number, text: text, at: at, force: explicitConflict)
                return
            }
            if conflict, let submitted, submitted.field == field, local <= submitted.at {
                applyRemoteValue(exerciseId: exerciseId, setNum: setNum, field: field, number: number, text: text, at: at, force: true)
            }
            return
        }
        let explicitConflict = conflict && submitted?.field == field
        if let remote = remoteStamps[stampKey], at <= remote, !explicitConflict { return }
        applyRemoteValue(exerciseId: exerciseId, setNum: setNum, field: field, number: number, text: text, at: at, force: explicitConflict)
    }

    public func applyRemote(exerciseId: String, setNum: Int, field: String, value: Double?, at: Date) {
        applyRemoteValue(exerciseId: exerciseId, setNum: setNum, field: field, number: value, text: nil, at: at)
    }

    public func applyRemoteText(exerciseId: String, setNum: Int, field: String, text: String?, at: Date) {
        applyRemoteValue(exerciseId: exerciseId, setNum: setNum, field: field, number: nil, text: text, at: at)
    }

    private func applyRemoteValue(
        exerciseId: String,
        setNum: Int,
        field: String,
        number: Double?,
        text: String?,
        at: Date,
        force: Bool = false
    ) {
        let stampKey = "\(exerciseId)|\(setNum)|\(field)"
        if !force {
            if let previous = remoteStamps[stampKey], at <= previous { return }
            if let local = localStamps[stampKey], at <= local { return }
        }
        remoteStamps[stampKey] = at
        var sets = logged[exerciseId] ?? [:]
        var set = sets[setNum] ?? LoggedSet(setNum: setNum)
        let cleared = number == nil && (text == nil || text?.isEmpty == true)
        switch field {
        case "reps":
            set.completedReps = cleared ? nil : number.map { Int($0) }
            set.repsAt = WatchTimestamp.string(from: at)
        case "weight":
            set.completedWeight = cleared ? nil : number
            set.weightAt = WatchTimestamp.string(from: at)
        case "time":
            set.completedTime = cleared ? nil : (text ?? number.map { WorkoutRules.formatRestClock(Int($0)) })
            set.timeAt = WatchTimestamp.string(from: at)
        case "distance":
            set.completedDistance = cleared ? nil : (text ?? number.map { String($0) })
            set.distanceAt = WatchTimestamp.string(from: at)
        default:
            break
        }
        let clearName: String? = {
            switch field {
            case "reps": return "completedReps"
            case "weight": return "completedWeight"
            case "time": return "completedTime"
            case "distance": return "completedDistance"
            default: return nil
            }
        }()
        if let clearName {
            var fields = Set(set.clearedFields)
            if cleared { fields.insert(clearName) } else { fields.remove(clearName) }
            set.clearedFields = Array(fields).sorted()
        }
        if let exercise = exercises.first(where: { $0.id == exerciseId }) {
            set.completed = WorkoutRules.setIsValidCompletion(
                kind: WorkoutRules.logKind(exercise),
                reps: set.completedReps,
                weight: set.completedWeight,
                time: set.completedTime,
                distance: set.completedDistance,
                requiresWeight: WorkoutRules.requiresWeight(exercise),
                requiresAssist: WorkoutRules.showsAssistBox(exercise)
            )
        }
        set.setLoggedAt = WatchTimestamp.string(from: at)
        sets[setNum] = set
        logged[exerciseId] = sets
    }

    public func summary(heartRate: Int?, calories: Int?) -> WorkoutSummaryStats {
        let prescribed = exercises.reduce(0) { $0 + $1.prescribedSets }
        let completed = logged.values.reduce(0) { partial, sets in
            partial + sets.values.filter(\.completed).count
        }
        return WorkoutSummaryStats(
            setsCompleted: completed,
            setsPrescribed: prescribed,
            durationSeconds: elapsedSeconds,
            averageHeartRate: heartRate,
            estimatedCalories: calories,
            incomplete: !allPrescribedSetsComplete()
        )
    }

    public func shouldWriteHealthKit(attemptId: String) -> Bool {
        if healthKitSavedAttemptIds.contains(attemptId) { return false }
        healthKitSavedAttemptIds.insert(attemptId)
        return true
    }

    public var currentDraftSetNum: Int {
        guard let exercise = displayedExercise ?? currentExercise else { return setNum }
        return displayedSetNum(for: exercise)
    }

    public func currentDraft() -> SetDraft {
        guard let exercise = displayedExercise ?? currentExercise else { return SetDraft() }
        let number = displayedSetNum(for: exercise)
        let draftSide = exercise.isUnilateral ? displayedSide(for: exercise) : nil
        return drafts[draftKey(exercise.id, number, draftSide)] ?? SetDraft()
    }

    private func displayedSetNum(for exercise: ExercisePrescription) -> Int {
        if exercise.id == currentExercise?.id { return setNum }
        return WorkoutRules.nextUnfinishedSet(exercise: exercise, logged: logged[exercise.id] ?? [:]) ?? 1
    }

    private func displayedSide(for exercise: ExercisePrescription) -> Side {
        if exercise.id == currentExercise?.id { return side }
        if let existing = logged[exercise.id]?[displayedSetNum(for: exercise)], existing.firstSideReps != nil, existing.completed == false {
            return .other
        }
        return .first
    }

    /// Boxing stores finished rounds the same way the iPhone timer does.
    public func recordBoxingRounds(exerciseId: String, rounds: Int, planned: Int, now: Date = Date()) {
        var sets = logged[exerciseId] ?? [:]
        let set = LoggedSet(
            setNum: 1,
            completedReps: rounds,
            completed: rounds > 0,
            setLoggedAt: WatchTimestamp.string(from: now)
        )
        sets[1] = set
        logged[exerciseId] = sets
        var draft = currentDraft()
        draft.reps = rounds
        drafts[draftKey(exerciseId, 1, nil)] = draft
        _ = planned
        syncStatus = .savedLocally
    }

    public func sideLabel() -> String? {
        guard let exercise = displayedExercise, exercise.isUnilateral else { return nil }
        let shown = displayedSide(for: exercise)
        return shown == .first ? "First Side" : "Other Side"
    }

    // MARK: - Private

    private func logUnilateral(
        exercise: ExercisePrescription,
        kind: ExerciseLogKind,
        draft: SetDraft,
        attempt: WorkoutAttempt,
        now: Date
    ) -> Bool {
        guard WorkoutRules.setIsValidCompletion(
            kind: kind,
            reps: draft.reps,
            weight: draft.weightLbs,
            time: draft.time,
            distance: draft.distance,
            requiresWeight: WorkoutRules.requiresWeight(exercise),
            requiresAssist: WorkoutRules.showsAssistBox(exercise)
        ) else {
            return false
        }
        var set = logged[exercise.id]?[setNum] ?? LoggedSet(setNum: setNum, targetReps: exercise.reps)
        lastUndo = UndoSnapshot(
            exerciseId: exercise.id,
            setNum: setNum,
            previous: logged[exercise.id]?[setNum],
            drafts: drafts,
            exerciseIndex: exerciseIndex,
            currentSet: setNum,
            side: side
        )
        if side == .first {
            set.firstSideReps = draft.reps
            set.firstSideWeight = draft.weightLbs
            set.firstSideTime = draft.time
            set.completed = false
            store(exerciseId: exercise.id, set: set)
            drafts[draftKey(exercise.id, setNum, .first)] = draft
            side = .other
            var other = SetDraft()
            other.reps = draft.reps
            other.weightLbs = draft.weightLbs
            other.time = draft.time
            drafts[draftKey(exercise.id, setNum, .other)] = other
            return true
        }
        set.otherSideReps = draft.reps
        set.otherSideWeight = draft.weightLbs
        set.otherSideTime = draft.time
        set.completedReps = draft.reps
        set.completedWeight = draft.weightLbs ?? set.firstSideWeight
        set.completedTime = draft.time ?? set.firstSideTime
        set.completedDistance = draft.distance
        let firstDone = (set.firstSideReps ?? 0) > 0
            || WorkoutRules.hasPositiveMeasure(set.firstSideTime)
            || WorkoutRules.hasPositiveMeasure(set.completedDistance)
        let otherDone = (set.otherSideReps ?? 0) > 0
            || WorkoutRules.hasPositiveMeasure(set.otherSideTime)
            || WorkoutRules.hasPositiveMeasure(draft.distance)
        set.completed = firstDone && otherDone
        set.setLoggedAt = WatchTimestamp.string(from: now)
        stampLoggedFields(&set, previous: logged[exercise.id]?[setNum], now: now)
        store(exerciseId: exercise.id, set: set)
        enqueue(exercise: exercise, set: set, previous: lastUndo?.previous, attempt: attempt, now: now)
        if set.completed {
            lastLoggedExerciseIndex = exerciseIndex
            lastLoggedSetNum = setNum
            advanceAfterLoggedSet(exercise: exercise)
        }
        return true
    }

    private func advanceAfterLoggedSet(exercise: ExercisePrescription) {
        let lastSet = setNum >= exercise.prescribedSets
        if let pos = WorkoutRules.supersetPosition(exercises: exercises, index: exerciseIndex) {
            let lastLetter = Self.letter(pos.count)
            if pos.letter != lastLetter {
                // Logging A advances directly to B, without rest.
                exerciseIndex += 1
                openCurrentExerciseAtNextUnfinishedSet()
                restRemaining = nil
                restRunning = false
                return
            }
            if !lastSet {
                // Logging B begins prescribed rest before the next round.
                startRestIfPrescribed(exercise)
                exerciseIndex -= letterIndex(pos.letter)
                openCurrentExerciseAtNextUnfinishedSet()
                return
            }
            restRemaining = nil
            restRunning = false
            goToNextUnfinishedExercise()
            return
        }

        if lastSet {
            // Do not start rest after an exercise's final set.
            restRemaining = nil
            restRunning = false
            goToNextUnfinishedExercise()
        } else {
            startRestIfPrescribed(exercise)
            setNum += 1
            side = .first
            seedDraftFromLoggedIfNeeded()
        }
    }

    private func partnerIndexOfGroupStart() -> Int {
        guard let pos = WorkoutRules.supersetPosition(exercises: exercises, index: exerciseIndex) else {
            return exerciseIndex
        }
        return exerciseIndex - letterIndex(pos.letter)
    }

    private func goToNextUnfinishedExercise() {
        let next = WorkoutRules.firstUnfinishedExerciseIndex(exercises: exercises, logged: logged)
        exerciseIndex = next
        openCurrentExerciseAtNextUnfinishedSet()
    }

    private func startRestIfPrescribed(_ exercise: ExercisePrescription) {
        guard let seconds = WorkoutRules.parseRestSeconds(exercise.rest) else { return }
        restTotal = seconds
        restRemaining = seconds
        restEndsAt = Date().addingTimeInterval(TimeInterval(seconds))
        restRunning = true
    }

    private func openCurrentExerciseAtNextUnfinishedSet() {
        guard let exercise = currentExercise else { return }
        setNum = WorkoutRules.nextUnfinishedSet(exercise: exercise, logged: logged[exercise.id] ?? [:])
            ?? exercise.prescribedSets
        side = .first
        if exercise.isUnilateral, let existing = logged[exercise.id]?[setNum], existing.firstSideReps != nil, existing.completed == false {
            side = .other
        }
        seedDraftFromLoggedIfNeeded()
    }

    private func seedDraftFromLoggedIfNeeded() {
        guard let exercise = currentExercise else { return }
        let key = draftKey(exercise.id, setNum, exercise.isUnilateral ? side : nil)
        if drafts[key] != nil { return }
        if let set = logged[exercise.id]?[setNum], set.completed || set.firstSideReps != nil {
            drafts[key] = SetDraft(
                reps: side == .other ? set.otherSideReps : (set.firstSideReps ?? set.completedReps),
                weightLbs: side == .other ? set.otherSideWeight : (set.firstSideWeight ?? set.completedWeight),
                time: set.completedTime,
                distance: set.completedDistance,
                confirmed: set.completed
            )
        }
    }

    private func mutateDraft(_ body: (inout SetDraft) -> Void) {
        guard let exercise = displayedExercise ?? currentExercise else { return }
        let number = displayedSetNum(for: exercise)
        let key = draftKey(exercise.id, number, exercise.isUnilateral ? displayedSide(for: exercise) : nil)
        var draft = drafts[key] ?? SetDraft()
        body(&draft)
        draft.confirmed = false
        drafts[key] = draft
    }

    private func store(exerciseId: String, set: LoggedSet) {
        var sets = logged[exerciseId] ?? [:]
        sets[set.setNum] = set
        logged[exerciseId] = sets
        syncStatus = .savedLocally
    }

    private func stampLoggedFields(_ set: inout LoggedSet, previous: LoggedSet?, now: Date) {
        let stamp = WatchTimestamp.string(from: now)
        var cleared = Set(previous?.clearedFields ?? [])
        if set.completedReps != previous?.completedReps {
            set.repsAt = stamp
            if set.completedReps == nil { cleared.insert("completedReps") } else { cleared.remove("completedReps") }
        } else {
            set.repsAt = previous?.repsAt
        }
        if set.completedWeight != previous?.completedWeight {
            set.weightAt = stamp
            if set.completedWeight == nil { cleared.insert("completedWeight") } else { cleared.remove("completedWeight") }
        } else {
            set.weightAt = previous?.weightAt
        }
        if set.completedTime != previous?.completedTime {
            set.timeAt = stamp
            if set.completedTime == nil { cleared.insert("completedTime") } else { cleared.remove("completedTime") }
        } else {
            set.timeAt = previous?.timeAt
        }
        if set.completedDistance != previous?.completedDistance {
            set.distanceAt = stamp
            if set.completedDistance == nil { cleared.insert("completedDistance") } else { cleared.remove("completedDistance") }
        } else {
            set.distanceAt = previous?.distanceAt
        }
        if previous == nil {
            if set.completedReps == nil { set.repsAt = nil; cleared.remove("completedReps") }
            if set.completedWeight == nil { set.weightAt = nil; cleared.remove("completedWeight") }
            if set.completedTime == nil { set.timeAt = nil; cleared.remove("completedTime") }
            if set.completedDistance == nil { set.distanceAt = nil; cleared.remove("completedDistance") }
        }
        set.clearedFields = Array(cleared).sorted()
    }

    private func enqueue(exercise: ExercisePrescription, set: LoggedSet, previous: LoggedSet?, attempt: WorkoutAttempt, now: Date) {
        func touch(_ field: String) {
            localStamps["\(exercise.id)|\(set.setNum)|\(field)"] = now
        }
        if set.completedReps != previous?.completedReps {
            touch("reps")
            queue(OutboxOp(
                clientId: clientId, date: logDate, dayId: day?.id ?? "", programId: program?.id ?? "",
                exerciseId: exercise.id, setNum: set.setNum, field: "reps",
                value: set.completedReps.map(Double.init), at: now, attemptId: attempt.id
            ))
        }
        if set.completedWeight != previous?.completedWeight {
            touch("weight")
            queue(OutboxOp(
                clientId: clientId, date: logDate, dayId: day?.id ?? "", programId: program?.id ?? "",
                exerciseId: exercise.id, setNum: set.setNum, field: "weight",
                value: set.completedWeight, at: now, attemptId: attempt.id
            ))
        }
        if set.completedTime != previous?.completedTime {
            touch("time")
            queue(OutboxOp(
                clientId: clientId, date: logDate, dayId: day?.id ?? "", programId: program?.id ?? "",
                exerciseId: exercise.id, setNum: set.setNum, field: "time",
                value: set.completedTime.flatMap { WorkoutRules.parseRestSeconds($0).map(Double.init) },
                at: now, attemptId: attempt.id, text: set.completedTime
            ))
        }
        if set.completedDistance != previous?.completedDistance {
            touch("distance")
            queue(OutboxOp(
                clientId: clientId, date: logDate, dayId: day?.id ?? "", programId: program?.id ?? "",
                exerciseId: exercise.id, setNum: set.setNum, field: "distance",
                value: nil, at: now, attemptId: attempt.id, text: set.completedDistance
            ))
        }
        syncStatus = .pendingSync
    }

    public func prescribedSetsComplete() -> Bool {
        allPrescribedSetsComplete()
    }

    private func allPrescribedSetsComplete() -> Bool {
        for exercise in exercises {
            for setNum in 1...exercise.prescribedSets {
                if logged[exercise.id]?[setNum]?.completed != true { return false }
            }
        }
        return !exercises.isEmpty
    }

    private func buildLog(incomplete: Bool, heartRate: Int?, calories: Int?, now: Date) -> WorkoutLogEntry {
        let exercisesLogged: [LoggedExercise] = exercises.map { exercise in
            let kind = WorkoutRules.logKind(exercise)
            let sets = (1...exercise.prescribedSets).map { number -> LoggedSet in
                if let existing = logged[exercise.id]?[number] { return existing }
                return LoggedSet(setNum: number, targetReps: exercise.reps, completed: false)
            }
            let boxing = kind == .boxing
            let roundsDone = sets.compactMap(\.completedReps).max() ?? 0
            return LoggedExercise(
                name: exercise.name,
                exerciseId: exercise.exerciseId,
                sets: sets,
                roundsPlanned: boxing ? (exercise.rounds ?? exercise.prescribedSets) : nil,
                roundsCompleted: boxing ? roundsDone : nil
            )
        }
        let minutes = elapsedSeconds >= 60 ? elapsedSeconds / 60 : nil
        return WorkoutLogEntry(
            id: attempt?.id ?? UUID().uuidString,
            date: logDate,
            programId: program?.id ?? "",
            programName: program?.name ?? "",
            dayId: day?.id ?? "",
            dayTitle: day?.title ?? "",
            exercises: exercisesLogged,
            loggedAt: WatchTimestamp.string(from: now),
            loggedBy: "client",
            durationMin: minutes,
            incomplete: incomplete,
            averageHeartRate: heartRate,
            estimatedCalories: calories
        )
    }

    private func draftKey(_ exerciseId: String, _ setNum: Int, _ side: Side?) -> String {
        if let side {
            return "\(exerciseId)|\(setNum)|\(side.rawValue)"
        }
        return "\(exerciseId)|\(setNum)"
    }

    private static func letter(_ count: Int) -> String {
        String(UnicodeScalar(64 + max(1, count))!)
    }

    private func letterIndex(_ letter: String) -> Int {
        Int(letter.unicodeScalars.first?.value ?? 65) - 65
    }
}

public struct SessionSnapshot: Codable, Sendable {
    public var program: SavedProgram?
    public var day: ProgramDay?
    public var attempt: WorkoutAttempt?
    public var history: [WorkoutLogEntry]
    public var clientId: String
    public var logged: [String: [String: LoggedSet]]
    public var drafts: [String: SetDraft]
    public var exerciseIndex: Int
    public var setNum: Int
    public var side: Side
    public var elapsedSeconds: Int
    public var elapsedAnchor: Date? = nil
    public var restRemaining: Int?
    public var restTotal: Int?
    public var restRunning: Bool
    public var restEndsAt: Date? = nil
    public var boxing: BoxingSession? = nil
    public var exerciseTimerSeconds: Int? = nil
    public var exerciseTimerRunning: Bool = false
    public var exerciseTimerEndsAt: Date? = nil
    public var pendingOps: [OutboxOp]
    public var issuedRevision: Int? = nil
    public var revisionHighWater: [String: Int]? = nil
    public var remoteStamps: [String: Date]?
    public var localStamps: [String: Date]?
    public var healthKitSavedAttemptIds: [String]
    public var phase: WorkoutPhase
    public var logDate: String
    public var prefs: WeightLoggingPrefs
    public var reviewingLoggedSet: Bool? = nil
    public var awayFromLive: Bool? = nil
    public var lastLoggedExerciseIndex: Int? = nil
    public var lastLoggedSetNum: Int? = nil
    public var liveExerciseIndex: Int? = nil
    public var liveSetNum: Int? = nil
    public var liveSide: Side? = nil

    public func loggedSets() -> [String: [Int: LoggedSet]] {
        var out: [String: [Int: LoggedSet]] = [:]
        for (exerciseId, sets) in logged {
            var mapped: [Int: LoggedSet] = [:]
            for (key, value) in sets {
                if let number = Int(key) { mapped[number] = value }
            }
            out[exerciseId] = mapped
        }
        return out
    }
}
