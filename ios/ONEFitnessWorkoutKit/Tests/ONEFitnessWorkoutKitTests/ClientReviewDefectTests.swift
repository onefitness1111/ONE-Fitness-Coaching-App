import XCTest
@testable import ONEFitnessWorkoutKit

private final class ReviewBackend: WatchBackend, @unchecked Sendable {
    var outcome: HTTPOutcome = .success
    var delay: UInt64 = 0
    var onUpload: (() -> Void)?
    var rowsByCall: [[String: Any]?] = []
    var liveRows: [[String: Any]] = []
    private(set) var sent: [OutboxOp] = []
    private(set) var finishes: [String] = []
    private(set) var calls: [String] = []
    var openedAttempt = ""
    var startedAttempt = ""

    func openAttempt(clientId: String, date: String, dayId: String, accessToken: String) async throws -> String {
        calls.append("watch_open_attempt")
        return openedAttempt
    }

    func startAttempt(clientId: String, date: String, dayId: String, programId: String, attemptId: String, accessToken: String) async throws -> String {
        calls.append("watch_start_attempt")
        return startedAttempt.isEmpty ? attemptId : startedAttempt
    }

    func endAttempt(attemptId: String, accessToken: String) async throws {
        calls.append("watch_end_attempt")
    }

    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws -> [String: Any]? {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        onUpload?()
        calls.append("watch_upsert_own_set")
        sent.append(op)
        if outcome != .success { throw BackendFailure(outcome: outcome) }
        if sent.count <= rowsByCall.count { return rowsByCall[sent.count - 1] }
        return nil
    }

    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {
        finishes.append(entry.id)
    }

    func loadLiveSets(clientId: String, dayId: String, programId: String, date: String, accessToken: String) async throws -> [[String: Any]] {
        calls.append("watch_live_sets")
        return liveRows
    }
}

final class ClientReviewDefectTests: XCTestCase {
    private func token(_ sub: String) -> String {
        let payload = Data("{\"sub\":\"\(sub)\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "aaa.\(payload).sig"
    }

    private func benchDay(sets: Int = 2) -> (SavedProgram, ProgramDay) {
        let exercise = ExercisePrescription(id: "bench", name: "Bench", sets: sets, reps: 8)
        let day = ProgramDay(id: "push", title: "Push", exercises: [exercise])
        let program = SavedProgram(id: "p", name: "P", status: "active", programDays: [day])
        return (program, day)
    }

    private func startedEngine(sets: Int = 2) -> SessionEngine {
        let engine = SessionEngine()
        let (program, day) = benchDay(sets: sets)
        engine.start(
            program: program,
            day: day,
            attempt: WorkoutAttempt(id: "attempt-a", clientId: "client-a", programId: "p", dayId: "push"),
            history: [],
            clientId: "client-a"
        )
        return engine
    }

    private func runtime(backend: ReviewBackend, storage: MemoryStorage = MemoryStorage(), health: MemoryHealthRecorder = MemoryHealthRecorder()) -> WatchRuntime {
        let runtime = WatchRuntime(storage: storage, backend: backend, health: health, token: { self.token("client-a") })
        runtime.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        let (program, day) = benchDay()
        runtime.programs = [program]
        runtime.start(program: program, day: day, attemptId: "attempt-a")
        return runtime
    }

    // MARK: P0-1

    func testNewerLocalRepsSurviveOlderAuthoritativeRow() {
        let engine = startedEngine()
        let t1 = Date(timeIntervalSince1970: 1_788_000_000)
        let t2 = t1.addingTimeInterval(30)
        engine.editReps(8)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet(now: t1))
        engine.openCompletedSet(1)
        engine.editReps(10)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet(now: t2))
        let submitted = OutboxOp(
            clientId: "client-a", date: "2026-12-30", dayId: "push", programId: "p",
            exerciseId: "bench", setNum: 1, field: "reps", value: 8, at: t1, attemptId: "attempt-a"
        )
        engine.applyAuthoritative(
            row: LiveSetRow(
                exerciseName: "bench",
                setNum: 1,
                reps: 8,
                weight: 40,
                repsAt: t1,
                weightAt: t1
            ),
            exerciseId: "bench",
            submitted: submitted,
            applied: true
        )
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedReps, 10)
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedWeight, 40)
        XCTAssertEqual(engine.logged["bench"]?[1]?.repsAt, WatchTimestamp.string(from: t2))
    }

    func testAuthoritativeConflictAppliesOnlyWhenLocalIsNotNewer() {
        let engine = startedEngine()
        let t1 = Date(timeIntervalSince1970: 1_788_000_100)
        engine.editReps(8)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet(now: t1))
        let submitted = engine.pendingOps.first { $0.field == "weight" }!
        engine.applyAuthoritative(
            row: LiveSetRow(
                exerciseName: "bench",
                setNum: 1,
                reps: 8,
                weight: 35,
                repsAt: t1,
                weightAt: t1,
                weightCleared: true
            ),
            exerciseId: "bench",
            submitted: submitted,
            applied: false
        )
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedReps, 8)
        XCTAssertNil(engine.logged["bench"]?[1]?.completedWeight)
        XCTAssertEqual(engine.logged["bench"]?[1]?.clearedFields, ["completedWeight"])
    }

    func testFlushPairsStoredRowWithTheSubmittedOp() async {
        let backend = ReviewBackend()
        backend.rowsByCall = [
            nil,
            nil,
            nil,
            [
                "reps": 6,
                "weight": 35,
                "reps_at": "2026-12-30T20:00:00Z",
                "weight_at": "2026-12-30T20:00:00Z",
            ],
        ]
        let runtime = runtime(backend: backend)
        let loggedAt = Date(timeIntervalSince1970: 1_788_100_000)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet(now: loggedAt))
        runtime.engine.skipRest()
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(45)
        XCTAssertTrue(runtime.engine.logSet(now: loggedAt.addingTimeInterval(5)))
        _ = await runtime.flush()
        XCTAssertEqual(backend.sent.count, 4)
        XCTAssertEqual(backend.sent.last?.setNum, 2)
        XCTAssertEqual(runtime.engine.logged["bench"]?[1]?.completedReps, 8)
        XCTAssertEqual(runtime.engine.logged["bench"]?[1]?.completedWeight, 40)
        XCTAssertEqual(runtime.engine.logged["bench"]?[2]?.completedReps, 6)
        XCTAssertEqual(runtime.engine.logged["bench"]?[2]?.completedWeight, 35)
    }

    // MARK: P0-2

    func testRestoreLoadsPrefsAndExerciseTimerFromTheVault() {
        let storage = MemoryStorage()
        let first = WatchRuntime(storage: storage, backend: ReviewBackend(), health: MemoryHealthRecorder(), token: { self.token("client-a") })
        first.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        let (program, day) = benchDay()
        first.programs = [program]
        first.start(program: program, day: day, attemptId: "attempt-a")
        first.engine.prefs = WeightLoggingPrefs(unit: .kg)
        let started = Date(timeIntervalSince1970: 1_788_000_200)
        first.now = { started }
        first.startExerciseTimer(now: started)
        first.persist()

        let restarted = WatchRuntime(storage: storage, backend: ReviewBackend(), health: MemoryHealthRecorder(), token: { self.token("client-a") }, now: { started })
        restarted.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        XCTAssertEqual(restarted.engine.prefs.unit, .kg)
        XCTAssertEqual(restarted.exerciseTimerSeconds, first.exerciseTimerSeconds)
        XCTAssertTrue(restarted.exerciseTimerRunning)
    }

    func testAccountSwitchRestoresTheOriginalBoxingClock() {
        let storage = MemoryStorage()
        let runtime = WatchRuntime(storage: storage, backend: ReviewBackend(), health: MemoryHealthRecorder(), token: { self.token("client-a") })
        runtime.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        let day = ProgramDay(
            id: "box",
            title: "Box",
            exercises: [ExercisePrescription(id: "jab", name: "Jab", sets: 1, reps: 0, rounds: 3, boxingDrill: true)],
            boxing: BoxingDayClock(totalRounds: 3, roundSeconds: 90, breakSeconds: 30)
        )
        let program = SavedProgram(id: "p", name: "P", status: "active", programDays: [day])
        runtime.programs = [program]
        runtime.start(program: program, day: day, attemptId: "attempt-box")
        let started = Date(timeIntervalSince1970: 1_788_000_300)
        runtime.now = { started }
        runtime.startBoxingTimer(now: started)
        runtime.persist()

        runtime.applyAuth(clientId: "client-b", accessToken: token("client-b"))
        XCTAssertNil(runtime.boxing)
        runtime.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        XCTAssertEqual(runtime.boxing?.clock.roundSeconds, 90)
        XCTAssertEqual(runtime.boxing?.phase, "work")
        XCTAssertTrue(runtime.boxing?.running == true)
    }

    func testFlushDoesNotRewindABoxingTickThatHappenedDuringUpload() async {
        let backend = ReviewBackend()
        backend.delay = 40_000_000
        let runtime = WatchRuntime(storage: MemoryStorage(), backend: backend, health: MemoryHealthRecorder(), token: { self.token("client-a") })
        runtime.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        let day = ProgramDay(
            id: "box",
            title: "Box",
            exercises: [ExercisePrescription(id: "jab", name: "Jab", sets: 1, reps: 0, rounds: 3, boxingDrill: true)],
            boxing: BoxingDayClock(totalRounds: 3, roundSeconds: 90, breakSeconds: 30)
        )
        let program = SavedProgram(id: "p", name: "P", status: "active", programDays: [day])
        runtime.programs = [program]
        runtime.start(program: program, day: day, attemptId: "attempt-box")
        runtime.startBoxingTimer(now: Date())
        runtime.engine.editReps(1)
        _ = runtime.engine.logSet()
        async let flushing = runtime.flush()
        try? await Task.sleep(nanoseconds: 10_000_000)
        runtime.tickBoxing(now: Date().addingTimeInterval(5))
        let during = runtime.boxing?.secondsLeft
        _ = await flushing
        XCTAssertEqual(runtime.boxing?.secondsLeft, during)
        XCTAssertLessThan(runtime.boxing?.secondsLeft ?? 90, 90)
    }

    func testFinishAfterReconcileGoesThroughRuntimeAndEndsHealthOnce() async {
        let health = MemoryHealthRecorder()
        let backend = ReviewBackend()
        let runtime = runtime(backend: backend, health: health)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        let entry = await runtime.finishAfterReconcile(early: true, heartRate: 120, calories: 40)
        XCTAssertEqual(entry?.id, "attempt-a")
        XCTAssertEqual(health.ends, ["attempt-a"])
        XCTAssertEqual(health.recordedAttemptIds, ["attempt-a"])
        XCTAssertEqual(runtime.sync.queue.finishes.map(\.id), ["attempt-a"])
    }

    // MARK: P0-3 / item 5

    func testRejectedChangesUseHeldStatusNotReconnect() async {
        let backend = ReviewBackend()
        backend.outcome = .rejected
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        _ = await runtime.flush()
        XCTAssertEqual(runtime.sync.queue.deadLetters.count, 2)
        XCTAssertEqual(runtime.syncStatus, .heldChanges)
        XCTAssertNotEqual(runtime.statusMessage, "Reconnect iPhone")
    }

    func testRetryDeadLettersPutsTheExactOpsBackOnTheQueue() async {
        let backend = ReviewBackend()
        backend.outcome = .rejected
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        _ = await runtime.flush()
        let rejectedIds = Set(runtime.sync.queue.deadLetters.compactMap(\.op?.opId))
        XCTAssertEqual(rejectedIds.count, 2)
        backend.outcome = .success
        runtime.retryDeadLetters()
        XCTAssertTrue(runtime.sync.queue.deadLetters.isEmpty)
        XCTAssertEqual(runtime.sync.queue.ops.count, 2)
        XCTAssertTrue(Set(runtime.sync.queue.ops.map(\.opId)).isDisjoint(with: rejectedIds))
        XCTAssertTrue(runtime.sync.queue.ops.allSatisfy { $0.revision > 0 })
        _ = await runtime.flush()
        XCTAssertTrue(runtime.sync.queue.ops.isEmpty)
        XCTAssertEqual(runtime.syncStatus, .synced)
    }

    func testDismissDeadLettersClearsHeldStatus() async {
        let backend = ReviewBackend()
        backend.outcome = .rejected
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        _ = await runtime.flush()
        runtime.dismissDeadLetters()
        XCTAssertTrue(runtime.sync.queue.deadLetters.isEmpty)
        XCTAssertNotEqual(runtime.syncStatus, .heldChanges)
        XCTAssertNotEqual(runtime.syncStatus, .actionRequired)
    }

    func testUnauthorizedFlushStaysReconnectRequired() async {
        let backend = ReviewBackend()
        backend.outcome = .unauthorized
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        _ = await runtime.flush()
        XCTAssertEqual(runtime.syncStatus, .actionRequired)
        XCTAssertEqual(runtime.statusMessage, "Reconnect iPhone")
        XCTAssertFalse(runtime.sync.queue.ops.isEmpty)
    }

    // MARK: P1-1

    func testWaiterDoesNotResendQuarantinedOpsOrReplayStoredRows() async {
        let backend = ReviewBackend()
        backend.delay = 30_000_000
        var queue = OutboxQueue(clientId: "client-a")
        queue.enqueue(OutboxOp(clientId: "client-a", date: "2026-12-30", dayId: "push", programId: "p", exerciseId: "bad", setNum: 1, field: "reps", value: 8, at: Date(), attemptId: "attempt-a"))
        let snapshot = queue
        let flusher = OutboxFlusher()
        await flusher.setSleep { _ in }
        backend.outcome = .rejected
        async let first = flusher.flush(queue: snapshot, accessToken: "token", backend: backend, includeAttempt: true)
        async let second = flusher.flush(queue: snapshot, accessToken: "token", backend: backend, includeAttempt: true)
        let firstResult = await first
        let secondResult = await second
        XCTAssertEqual(backend.sent.count, 1)
        XCTAssertEqual(firstResult.1.quarantined, 1)
        XCTAssertEqual(secondResult.1.quarantined, 0)
        XCTAssertTrue(secondResult.1.sentOps.isEmpty)
        XCTAssertTrue(secondResult.1.sentRows.isEmpty)
        XCTAssertTrue(secondResult.0.ops.isEmpty)
        XCTAssertEqual(secondResult.0.deadLetters.count, 1)
    }

    func testRevisionIsAlwaysGreaterThanSeenAndIssued() {
        var issued = 5
        var highWater = ["client-a|2026-12-30|push|p|bench|1|reps|attempt-a": 4]
        let incoming = OutboxOp(
            clientId: "client-a", date: "2026-12-30", dayId: "push", programId: "p",
            exerciseId: "bench", setNum: 1, field: "reps", value: 9, at: Date(), attemptId: "attempt-a",
            opId: "", revision: 0
        )
        let queued = WorkoutRules.queueLiveLogOp([], incoming, issued: &issued, highWater: &highWater)
        XCTAssertEqual(queued.count, 1)
        XCTAssertEqual(queued[0].revision, 6)
        XCTAssertEqual(issued, 6)
    }

    func testAcknowledgedRevisionCannotBeRequeuedFromAStaleEngineOp() async {
        let backend = ReviewBackend()
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        let acked = runtime.engine.pendingOps
        _ = await runtime.flush()
        XCTAssertTrue(runtime.engine.pendingOps.isEmpty)
        XCTAssertEqual(acked.count, 2)
        runtime.persist()
        XCTAssertTrue(runtime.sync.queue.ops.isEmpty)
        XCTAssertEqual(backend.sent.count, 2)
    }

    // MARK: P1-2

    func testLogSetStampsOnlyFieldsThatWereEntered() {
        let engine = startedEngine()
        let now = Date(timeIntervalSince1970: 1_788_000_400)
        engine.editReps(8)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet(now: now))
        let set = engine.logged["bench"]?[1]
        XCTAssertEqual(set?.repsAt, WatchTimestamp.string(from: now))
        XCTAssertEqual(set?.weightAt, WatchTimestamp.string(from: now))
        XCTAssertNil(set?.timeAt)
        XCTAssertNil(set?.distanceAt)
        XCTAssertEqual(Set(engine.pendingOps.map(\.field)), ["reps", "weight"])
    }

    func testEditingALoggedSetAndClearingWeightQueuesAClear() {
        let engine = SessionEngine()
        let exercise = ExercisePrescription(id: "pushup", name: "Push-up", sets: 1, reps: 8)
        let day = ProgramDay(id: "push", title: "Push", exercises: [exercise])
        engine.start(
            program: SavedProgram(id: "p", name: "P", status: "active", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "attempt-a", clientId: "client-a", programId: "p", dayId: "push"),
            history: [],
            clientId: "client-a"
        )
        let first = Date(timeIntervalSince1970: 1_788_000_500)
        let second = first.addingTimeInterval(20)
        engine.editReps(8)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet(now: first))
        engine.markSynced()
        engine.openCompletedSet(1)
        engine.editReps(8)
        engine.editWeightLbs(nil)
        XCTAssertTrue(engine.logSet(now: second))
        XCTAssertNil(engine.logged["pushup"]?[1]?.completedWeight)
        XCTAssertEqual(engine.logged["pushup"]?[1]?.clearedFields, ["completedWeight"])
        XCTAssertEqual(engine.logged["pushup"]?[1]?.weightAt, WatchTimestamp.string(from: second))
        XCTAssertTrue(engine.pendingOps.contains { $0.field == "weight" && $0.value == nil && $0.setNum == 1 })
    }

    func testUnilateralLogStampsCompletedFields() {
        let engine = SessionEngine()
        let exercise = ExercisePrescription(id: "raise", name: "Raise", sets: 1, reps: 10, laterality: "unilateral")
        let day = ProgramDay(id: "push", title: "Push", exercises: [exercise])
        engine.start(
            program: SavedProgram(id: "p", name: "P", status: "active", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "attempt-a", clientId: "client-a", programId: "p", dayId: "push"),
            history: [],
            clientId: "client-a"
        )
        let now = Date(timeIntervalSince1970: 1_788_000_600)
        engine.editReps(10)
        engine.editWeightLbs(20)
        XCTAssertTrue(engine.logSet(now: now))
        engine.editReps(10)
        engine.editWeightLbs(20)
        XCTAssertTrue(engine.logSet(now: now))
        XCTAssertEqual(engine.logged["raise"]?[1]?.repsAt, WatchTimestamp.string(from: now))
        XCTAssertEqual(engine.logged["raise"]?[1]?.weightAt, WatchTimestamp.string(from: now))
        XCTAssertNil(engine.logged["raise"]?[1]?.timeAt)
        XCTAssertNil(engine.logged["raise"]?[1]?.distanceAt)
    }

    // MARK: P1-3

    func testBoxingTimerSurvivesPersistAndRestore() {
        let storage = MemoryStorage()
        let started = Date(timeIntervalSince1970: 1_788_000_700)
        var clock = started
        let runtime = WatchRuntime(storage: storage, backend: ReviewBackend(), health: MemoryHealthRecorder(), token: { self.token("client-a") }, now: { clock })
        runtime.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        let day = ProgramDay(
            id: "box",
            title: "Box",
            exercises: [ExercisePrescription(id: "jab", name: "Jab", sets: 1, reps: 0, rounds: 3, boxingDrill: true)],
            boxing: BoxingDayClock(totalRounds: 3, roundSeconds: 90, breakSeconds: 30)
        )
        runtime.programs = [SavedProgram(id: "p", name: "P", status: "active", programDays: [day])]
        runtime.start(program: runtime.programs[0], day: day, attemptId: "attempt-box")
        runtime.startBoxingTimer(now: started)
        clock = started.addingTimeInterval(12)
        runtime.tickBoxing(now: clock)

        var restoredClock = clock
        let restarted = WatchRuntime(storage: storage, backend: ReviewBackend(), health: MemoryHealthRecorder(), token: { self.token("client-a") }, now: { restoredClock })
        restarted.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        XCTAssertEqual(restarted.boxing?.phase, "work")
        XCTAssertTrue(restarted.boxing?.running == true)
        XCTAssertEqual(restarted.boxing?.secondsLeft, 78)
    }

    func testFinishBoxingDayDoesNotCountTheLastRoundTwice() {
        let runtime = WatchRuntime(storage: MemoryStorage(), backend: ReviewBackend(), health: MemoryHealthRecorder(), token: { self.token("client-a") })
        runtime.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        let day = ProgramDay(
            id: "box",
            title: "Box",
            exercises: [ExercisePrescription(id: "jab", name: "Jab", sets: 1, reps: 0, rounds: 2, boxingDrill: true)],
            boxing: BoxingDayClock(totalRounds: 2, roundSeconds: 30, breakSeconds: 10)
        )
        runtime.programs = [SavedProgram(id: "p", name: "P", status: "active", programDays: [day])]
        runtime.start(program: runtime.programs[0], day: day, attemptId: "attempt-box")
        runtime.startBoxingTimer()
        runtime.completeBoxingRound()
        runtime.skipBoxingPhase()
        runtime.completeBoxingRound()
        XCTAssertEqual(runtime.boxing?.finishedRounds, 2)
        XCTAssertEqual(runtime.boxing?.roundsByExercise["jab"], 2)
        XCTAssertTrue(runtime.finishBoxingDay())
        XCTAssertEqual(runtime.boxing?.roundsByExercise["jab"], 2)
        XCTAssertEqual(runtime.engine.logged["jab"]?[1]?.completedReps, 2)
    }

    func testProgramsArrivalConsumesAPendingPhoneStart() {
        let runtime = WatchRuntime(storage: MemoryStorage(), backend: ReviewBackend(), health: MemoryHealthRecorder(), token: { self.token("client-a") })
        runtime.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        runtime.applyRemoteStart(programId: "p", dayId: "box", attemptId: "attempt-box", senderClientId: "client-a")
        XCTAssertNil(runtime.engine.attempt)
        XCTAssertEqual(runtime.sync.pendingStart?.attemptId, "attempt-box")
        let day = ProgramDay(
            id: "box",
            title: "Box",
            exercises: [ExercisePrescription(id: "jab", name: "Jab", sets: 1, reps: 0, rounds: 3, boxingDrill: true)],
            boxing: BoxingDayClock(totalRounds: 3, roundSeconds: 90, breakSeconds: 30)
        )
        runtime.applyPrograms([SavedProgram(id: "p", name: "P", status: "active", programDays: [day])], history: [])
        XCTAssertEqual(runtime.engine.attempt?.id, "attempt-box")
        XCTAssertEqual(runtime.boxing?.clock.roundSeconds, 90)
        XCTAssertNil(runtime.sync.pendingStart)
    }

    func testPhoneStartBoxingUsesRuntimeApplyRemoteStart() {
        let health = MemoryHealthRecorder()
        let runtime = WatchRuntime(storage: MemoryStorage(), backend: ReviewBackend(), health: health, token: { self.token("client-a") })
        runtime.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        let day = ProgramDay(
            id: "box",
            title: "Box",
            exercises: [ExercisePrescription(id: "jab", name: "Jab", sets: 1, reps: 0, rounds: 3, boxingDrill: true)],
            boxing: BoxingDayClock(totalRounds: 3, roundSeconds: 90, breakSeconds: 30)
        )
        runtime.programs = [SavedProgram(id: "p", name: "P", status: "active", programDays: [day])]
        runtime.applyRemoteStart(programId: "p", dayId: "box", attemptId: "attempt-box", senderClientId: "client-a")
        XCTAssertEqual(runtime.engine.attempt?.id, "attempt-box")
        XCTAssertEqual(runtime.boxing?.clock.roundSeconds, 90)
        XCTAssertEqual(health.starts.last?.0, "attempt-box")
        XCTAssertEqual(health.starts.last?.1, .boxing)
    }

    // MARK: P1-4

    func testBoxingDrillWithoutDayClockStillUsesBoxingActivity() {
        let day = ProgramDay(
            id: "box",
            title: "Box",
            exercises: [ExercisePrescription(id: "jab", name: "Jab", sets: 1, reps: 0, rounds: 3, boxingDrill: true)]
        )
        XCTAssertEqual(HealthDecision.activity(for: day), .boxing)
    }

    func testSignOutDiscardsHealthWorkoutInsteadOfSavingIt() {
        let health = MemoryHealthRecorder()
        let runtime = runtime(backend: ReviewBackend(), health: health)
        runtime.signOut()
        XCTAssertEqual(health.discards, ["attempt-a"])
        XCTAssertTrue(health.ends.isEmpty)
        XCTAssertTrue(health.recordedAttemptIds.isEmpty)
    }

    func testSignOutDoesNotEndTheServerAttempt() {
        let backend = ReviewBackend()
        let runtime = runtime(backend: backend)
        runtime.signOut()
        XCTAssertFalse(backend.calls.contains("watch_end_attempt"))
    }

    func testRetryKeepsANewerQueuedEditAndIssuesAFreshRevision() async {
        let backend = ReviewBackend()
        backend.outcome = .rejected
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        _ = await runtime.flush()
        let rejectedReps = runtime.sync.queue.deadLetters.compactMap(\.op).first { $0.field == "reps" }!
        runtime.engine.openCompletedSet(1)
        runtime.engine.editReps(12)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        runtime.persist()
        let newer = runtime.sync.queue.ops.first { $0.field == "reps" }
        XCTAssertEqual(newer?.value, 12)
        runtime.retryDeadLetters()
        let reps = runtime.sync.queue.ops.filter { $0.field == "reps" }
        XCTAssertEqual(reps.count, 1)
        XCTAssertEqual(reps.first?.value, 12)
        XCTAssertNotEqual(reps.first?.opId, rejectedReps.opId)
    }

    func testOlderAuthoritativeSiblingDoesNotRewindANewerRemoteStamp() {
        let engine = startedEngine()
        let t1 = Date(timeIntervalSince1970: 1_788_100_000)
        let t3 = t1.addingTimeInterval(40)
        engine.applyRemote(exerciseId: "bench", setNum: 1, field: "weight", value: 50, at: t3)
        let submitted = OutboxOp(
            clientId: "client-a", date: "2026-12-30", dayId: "push", programId: "p",
            exerciseId: "bench", setNum: 1, field: "reps", value: 8, at: t1, attemptId: "attempt-a"
        )
        engine.applyAuthoritative(
            row: LiveSetRow(exerciseName: "bench", setNum: 1, reps: 8, weight: 40, repsAt: t1, weightAt: t1),
            exerciseId: "bench",
            submitted: submitted,
            applied: true
        )
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedWeight, 50)
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedReps, 8)
    }

    func testRecursiveFlushKeepsFinishesFromTheFirstPass() async throws {
        let backend = ReviewBackend()
        backend.delay = 40_000_000
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        let entry = runtime.engine.finish(early: true, heartRate: nil, calories: nil)
        XCTAssertNotNil(entry)
        if let entry { runtime.sync.queue.enqueueFinish(entry) }
        runtime.persist()
        async let first = runtime.flush()
        try await Task.sleep(nanoseconds: 15_000_000)
        runtime.sync.queue.enqueue(OutboxOp(
            clientId: "client-a", date: runtime.engine.logDate, dayId: "push", programId: "p",
            exerciseId: "bench", setNum: 2, field: "reps", value: 6, at: Date(), attemptId: "attempt-a"
        ))
        let report = await first
        XCTAssertFalse(report.sentFinishes.isEmpty)
        XCTAssertTrue(backend.finishes.contains("attempt-a"))
    }

    func testWatchRuntimeCallsStartOpenAndEndAttempt() async {
        let backend = ReviewBackend()
        backend.openedAttempt = "attempt-a"
        let runtime = runtime(backend: backend)
        await runtime.pullLiveSets()
        XCTAssertTrue(backend.calls.contains("watch_open_attempt"))
        XCTAssertEqual(runtime.engine.attempt?.id, "attempt-a")
        XCTAssertTrue(backend.calls.contains("watch_live_sets"))
        XCTAssertFalse(backend.calls.contains("live_set_logs"))
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        _ = await runtime.flush()
        XCTAssertTrue(backend.calls.contains("watch_start_attempt"))
        XCTAssertTrue(backend.calls.contains("watch_upsert_own_set"))
        await runtime.discardWorkout()
        XCTAssertTrue(backend.calls.contains("watch_end_attempt"))
    }

    func testFinishingAnOlderAttemptDoesNotClearTheNewHealthSession() {
        XCTAssertFalse(HealthDecision.shouldClearActiveSession(activeAttemptId: "attempt-b", endingAttemptId: "attempt-a"))
        XCTAssertTrue(HealthDecision.shouldClearActiveSession(activeAttemptId: "attempt-a", endingAttemptId: "attempt-a"))
    }

    func testHealthRecordsAnAttemptOnceWithoutAPhoneSavedFlag() {
        XCTAssertTrue(HealthDecision.shouldRecord(attemptId: "attempt-a", alreadySaved: []))
        XCTAssertFalse(HealthDecision.shouldRecord(attemptId: "attempt-a", alreadySaved: ["attempt-a"]))
        let health = MemoryHealthRecorder()
        health.end(attemptId: "attempt-a")
        health.end(attemptId: "attempt-a")
        XCTAssertEqual(health.recordedAttemptIds, ["attempt-a"])
    }

    // MARK: item 6 / P2-1 merge through the engine, not a pre-merged row

    func testMergeVectorsApplyOlderThenNewerThroughTheEngine() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("test/watch_merge_vectors.json")
        let data = try Data(contentsOf: url)
        let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let cases = root["cases"] as! [[String: Any]]
        XCTAssertEqual(cases.count, 9)
        for item in cases {
            let engine = startedEngine(sets: 1)
            applyVector(item["older"] as! [String: Any], to: engine)
            applyVector(item["newer"] as! [String: Any], to: engine)
            let expect = item["expect"] as! [String: Any]
            let set = engine.logged["bench"]?[1]
            let name = item["name"] as! String
            if expect["completedReps"] is NSNull {
                XCTAssertNil(set?.completedReps, name)
            } else if let reps = expect["completedReps"] as? NSNumber {
                XCTAssertEqual(set?.completedReps, reps.intValue, name)
            }
            if expect["completedWeight"] is NSNull {
                XCTAssertNil(set?.completedWeight, name)
            } else if let weight = expect["completedWeight"] as? NSNumber {
                XCTAssertEqual(set?.completedWeight, weight.doubleValue, name)
            }
            if let cleared = expect["clearedFields"] as? [String] {
                let engineClears = Set((set?.clearedFields ?? []).filter {
                    ["completedReps", "completedWeight", "completedTime", "completedDistance"].contains($0)
                })
                let expectedEngineClears = Set(cleared.filter {
                    ["completedReps", "completedWeight", "completedTime", "completedDistance"].contains($0)
                })
                XCTAssertEqual(engineClears, expectedEngineClears, name)
            }
            if let repsAt = expect["repsAt"] as? String {
                XCTAssertEqual(WatchTimestamp.date(from: set?.repsAt), WatchTimestamp.date(from: repsAt), name)
            }
            if expect.keys.contains("completedTime") {
                if expect["completedTime"] is NSNull {
                    XCTAssertNil(set?.completedTime, name)
                } else if let time = expect["completedTime"] as? String {
                    XCTAssertEqual(set?.completedTime, time, name)
                }
            }
        }
    }

    func testPersistDuringFlushDoesNotResurrectASentOp() async throws {
        let backend = ReviewBackend()
        backend.delay = 40_000_000
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        async let first = runtime.flush()
        try await Task.sleep(nanoseconds: 15_000_000)
        runtime.persist()
        _ = await first
        XCTAssertEqual(backend.sent.count, 2)
        XCTAssertTrue(runtime.sync.queue.ops.isEmpty)
        XCTAssertTrue(runtime.engine.pendingOps.isEmpty)

        // Crash window: queue already dropped the sent ops, engine snapshot still lists them.
        runtime.engine.markPending()
        var stale = runtime.engine.snapshot()
        stale.pendingOps = backend.sent
        runtime.engine.restore(stale)
        runtime.persist()
        XCTAssertTrue(runtime.sync.queue.ops.isEmpty)
        _ = await runtime.flush()
        XCTAssertEqual(backend.sent.count, 2)
    }

    func testOpAddedDuringFlushIsDrainedWithoutASecondManualFlush() async throws {
        let backend = ReviewBackend()
        backend.delay = 40_000_000
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        async let first = runtime.flush()
        try await Task.sleep(nanoseconds: 15_000_000)
        runtime.engine.skipRest()
        runtime.engine.editReps(9)
        runtime.engine.editWeightLbs(45)
        XCTAssertTrue(runtime.engine.logSet())
        runtime.persist()
        _ = await first
        XCTAssertEqual(backend.sent.count, 4)
        XCTAssertEqual(Set(backend.sent.map { "\($0.setNum):\($0.field):\($0.value ?? -1)" }), [
            "1:reps:8.0",
            "1:weight:40.0",
            "2:reps:9.0",
            "2:weight:45.0",
        ])
        XCTAssertTrue(runtime.sync.queue.ops.isEmpty)
    }

    private func applyVector(_ raw: [String: Any], to engine: SessionEngine) {
        let cleared = (raw["clearedFields"] as? [String]) ?? []
        if raw["repsAt"] != nil || raw["completedReps"] != nil || cleared.contains("completedReps") {
            if let at = WatchTimestamp.date(from: raw["repsAt"] ?? raw["setLoggedAt"]) {
                engine.applyRemote(
                    exerciseId: "bench",
                    setNum: 1,
                    field: "reps",
                    value: cleared.contains("completedReps") ? nil : (raw["completedReps"] as? NSNumber)?.doubleValue,
                    at: at
                )
            }
        }
        if raw["weightAt"] != nil || raw["completedWeight"] != nil || cleared.contains("completedWeight") {
            if let at = WatchTimestamp.date(from: raw["weightAt"] ?? raw["setLoggedAt"]) {
                engine.applyRemote(
                    exerciseId: "bench",
                    setNum: 1,
                    field: "weight",
                    value: cleared.contains("completedWeight") ? nil : (raw["completedWeight"] as? NSNumber)?.doubleValue,
                    at: at
                )
            }
        }
        if raw["timeAt"] != nil || raw["completedTime"] != nil || cleared.contains("completedTime") {
            if let at = WatchTimestamp.date(from: raw["timeAt"] ?? raw["setLoggedAt"]) {
                engine.applyRemoteText(
                    exerciseId: "bench",
                    setNum: 1,
                    field: "time",
                    text: cleared.contains("completedTime") ? nil : raw["completedTime"] as? String,
                    at: at
                )
            }
        }
        if raw["distanceAt"] != nil || raw["completedDistance"] != nil || cleared.contains("completedDistance") {
            if let at = WatchTimestamp.date(from: raw["distanceAt"] ?? raw["setLoggedAt"]) {
                engine.applyRemoteText(
                    exerciseId: "bench",
                    setNum: 1,
                    field: "distance",
                    text: cleared.contains("completedDistance") ? nil : raw["completedDistance"] as? String,
                    at: at
                )
            }
        }
    }
}
