import XCTest
@testable import ONEFitnessWorkoutKit

final class AuditGateTests: XCTestCase {
    func testHTTP401IsUnauthorizedAndRetries() {
        let outcome = HTTPOutcome.classify(status: 401, body: "JWT expired")
        XCTAssertEqual(outcome, .unauthorized)
        XCTAssertTrue(outcome.shouldRetry)
        XCTAssertFalse(outcome.shouldQuarantine)
    }

    func testWatchRPCAuthorization400IsHeldAside() {
        let body = "{\"code\":\"P0001\",\"details\":null,\"hint\":null,\"message\":\"Not allowed.\"}"
        let outcome = HTTPOutcome.classify(status: 400, body: body)
        XCTAssertEqual(outcome, .forbidden)
        XCTAssertTrue(outcome.shouldQuarantine)
        XCTAssertFalse(outcome.shouldRetry)
    }

    func testHTTP403IsForbiddenAndDoesNotBlockTheQueue() {
        let outcome = HTTPOutcome.classify(status: 403, body: "Not allowed")
        XCTAssertEqual(outcome, .forbidden)
        XCTAssertTrue(outcome.shouldQuarantine)
        XCTAssertFalse(outcome.shouldRetry)
        XCTAssertFalse(outcome.isSuccess)
    }

    func testHTTP500RetriesAndIsNeverSuccess() {
        let outcome = HTTPOutcome.classify(status: 500, body: "boom")
        XCTAssertEqual(outcome, .server)
        XCTAssertTrue(outcome.shouldRetry)
        XCTAssertFalse(outcome.isSuccess)
    }

    func testHTTP2xxIsTheOnlySuccess() {
        XCTAssertTrue(HTTPOutcome.classify(status: 204, body: "").isSuccess)
        XCTAssertFalse(HTTPOutcome.classify(status: 199, body: "").isSuccess)
    }

    func testMissingTimeEndpointDoesNotAcknowledgeTheOperation() async {
        let backend = FakeBackend(upsert: .missingFunction, finish: .success)
        var queue = OutboxQueue(clientId: "client-a")
        var timed = op(exercise: "Plank", set: 1)
        timed.field = "time"
        queue.enqueue(timed)
        let flusher = OutboxFlusher()
        await flusher.setSleep { _ in }
        let (next, report) = await flusher.flush(queue: queue, accessToken: "token", backend: backend, includeAttempt: true)
        XCTAssertEqual(next.ops.count, 1)
        XCTAssertTrue(report.sentOps.isEmpty)
        XCTAssertTrue(report.stoppedForRetry)
    }

    func testMissingFunctionIsDetected() {
        XCTAssertEqual(
            HTTPOutcome.classify(status: 404, body: "Could not find the function"),
            .missingFunction
        )
    }

    func testFractionalTimestampsRoundTrip() {
        let date = Date(timeIntervalSince1970: 1_788_000_000.456)
        let text = WatchTimestamp.string(from: date)
        XCTAssertTrue(text.contains("."))
        let parsed = WatchTimestamp.date(from: text)
        XCTAssertEqual(parsed?.timeIntervalSince1970 ?? 0, date.timeIntervalSince1970, accuracy: 0.002)
        XCTAssertNotNil(WatchTimestamp.date(from: "2026-12-30T12:00:00.123Z"))
        XCTAssertNotNil(WatchTimestamp.date(from: "2026-12-30T12:00:00Z"))
    }

    func testExpiredTokenKeepsTheFinishQueued() async {
        let backend = FakeBackend(upsert: .success, finish: .unauthorized)
        var queue = OutboxQueue(clientId: "client-a")
        queue.enqueueFinish(sampleLog(id: "attempt-1"))
        let flusher = OutboxFlusher()
        let (next, report) = await flusher.flush(queue: queue, accessToken: "expired", backend: backend, includeAttempt: true)
        XCTAssertTrue(report.unauthorized)
        XCTAssertEqual(next.finishes.map(\.id), ["attempt-1"])
        XCTAssertTrue(report.sentFinishes.isEmpty)
    }

    func testOneRejectedOpDoesNotBlockLaterOps() async {
        let backend = FakeBackend(finish: .success, upsertByExercise: ["bad": .forbidden, "good": .success])
        var queue = OutboxQueue(clientId: "client-a")
        queue.enqueue(op(exercise: "bad", set: 1))
        queue.enqueue(op(exercise: "good", set: 1))
        let flusher = OutboxFlusher()
        let (next, report) = await flusher.flush(queue: queue, accessToken: "token", backend: backend, includeAttempt: true)
        XCTAssertEqual(report.quarantined, 1)
        XCTAssertTrue(next.ops.isEmpty)
        XCTAssertEqual(next.deadLetters.count, 1)
        XCTAssertEqual(backend.upserted, ["bad", "good"])
    }

    func testSecondOfflineFinishDoesNotOverwriteTheFirst() {
        var queue = OutboxQueue(clientId: "client-a")
        queue.enqueueFinish(sampleLog(id: "attempt-1"))
        queue.enqueueFinish(sampleLog(id: "attempt-2"))
        XCTAssertEqual(queue.finishes.map(\.id), ["attempt-1", "attempt-2"])
    }

    func testConcurrentFlushIsSingleFlight() async {
        let backend = FakeBackend(upsert: .success, finish: .success, delayNanoseconds: 30_000_000)
        var queue = OutboxQueue(clientId: "client-a")
        queue.enqueue(op(exercise: "Bench", set: 1))
        let snapshot = queue
        let flusher = OutboxFlusher()
        async let first = flusher.flush(queue: snapshot, accessToken: "token", backend: backend, includeAttempt: true)
        async let second = flusher.flush(queue: snapshot, accessToken: "token", backend: backend, includeAttempt: true)
        _ = await (first, second)
        XCTAssertEqual(backend.upsertCount, 1)
        XCTAssertEqual(backend.upserted, ["Bench"])
    }

    func testEditsAddedDuringFlushStayQueued() async {
        let backend = FakeBackend(upsert: .success, finish: .success)
        var queue = OutboxQueue(clientId: "client-a")
        queue.enqueue(op(exercise: "Bench", set: 1))
        let sent = queue.ops
        queue.enqueue(op(exercise: "Bench", set: 2))
        queue.markOpsSent(sent)
        XCTAssertEqual(queue.ops.map(\.setNum), [2])
        _ = backend
    }

    func testOfflineForceCloseRestoresPendingFinishAndOps() {
        let storage = MemoryStorage()
        let vault = AccountVault(storage: storage)
        var queue = OutboxQueue(clientId: "client-a")
        queue.enqueue(op(exercise: "Bench", set: 1))
        queue.enqueueFinish(sampleLog(id: "attempt-offline"))
        vault.saveOutbox(queue)
        vault.saveClientId("client-a")
        let restored = vault.loadOutbox(clientId: "client-a")
        XCTAssertEqual(restored.ops.count, 1)
        XCTAssertEqual(restored.finishes.map(\.id), ["attempt-offline"])
    }

    func testAccountSwitchDoesNotShowThePreviousProgram() {
        let storage = MemoryStorage()
        let vault = AccountVault(storage: storage)
        vault.savePrograms([SavedProgram(id: "old", name: "Old", programDays: [])], history: [], clientId: "client-a")
        vault.savePrograms([SavedProgram(id: "new", name: "New", programDays: [])], history: [], clientId: "client-b")
        XCTAssertEqual(vault.loadPrograms(clientId: "client-b").map(\.id), ["new"])
        XCTAssertEqual(vault.loadPrograms(clientId: "client-a").map(\.id), ["old"])
    }

    func testSignOutKeepsUnsyncedWorkBoundToTheClient() {
        let storage = MemoryStorage()
        let vault = AccountVault(storage: storage)
        var queue = OutboxQueue(clientId: "client-a")
        queue.enqueueFinish(sampleLog(id: "kept"))
        vault.saveOutbox(queue)
        vault.saveClientId("client-a")
        vault.clearActiveClientMarker()
        XCTAssertEqual(vault.loadClientId(), "")
        XCTAssertEqual(vault.loadOutbox(clientId: "client-a").finishes.map(\.id), ["kept"])
        XCTAssertTrue(vault.loadOutbox(clientId: "client-b").finishes.isEmpty)
    }

    func testTwoSameDayAttemptsStaySeparateAfterMigration() {
        let current = LiveSetRow(exerciseName: "Bench", setNum: 1, attemptId: "attempt-b")
        let other = LiveSetRow(exerciseName: "Bench", setNum: 1, attemptId: "attempt-a")
        XCTAssertTrue(LiveReconcile.belongsToAttempt(current, attemptId: "attempt-b", migrationApplied: true))
        XCTAssertFalse(LiveReconcile.belongsToAttempt(other, attemptId: "attempt-b", migrationApplied: true))
    }

    func testLegacyEndedRowDoesNotFinishANewAttempt() {
        let legacy = LiveSetRow(exerciseName: "Bench", setNum: 1, endedAt: Date(), attemptId: nil)
        XCTAssertFalse(LiveReconcile.shouldApplyRemoteFinish(row: legacy, currentAttemptId: "attempt-new"))
        let matching = LiveSetRow(exerciseName: "Bench", setNum: 1, endedAt: Date(), attemptId: "attempt-new")
        XCTAssertTrue(LiveReconcile.shouldApplyRemoteFinish(row: matching, currentAttemptId: "attempt-new"))
    }

    func testRemoteNullClearsALoggedField() {
        let engine = SampleData.startedEngine()
        let first = Date()
        engine.applyRemote(exerciseId: "rx-bench", setNum: 1, field: "reps", value: 10, at: first)
        engine.applyRemote(exerciseId: "rx-bench", setNum: 1, field: "reps", value: nil, at: first.addingTimeInterval(1))
        XCTAssertNil(engine.logged["rx-bench"]?[1]?.completedReps)
    }

    func testTimeAndDistanceTextAreApplied() {
        let engine = SampleData.startedEngine()
        engine.swipeToExercise(4)
        let at = Date()
        engine.applyRemoteText(exerciseId: "rx-plank", setNum: 1, field: "time", text: "0:30", at: at)
        XCTAssertEqual(engine.logged["rx-plank"]?[1]?.completedTime, "0:30")
        engine.swipeToExercise(5)
        engine.applyRemoteText(exerciseId: "rx-row-erg", setNum: 1, field: "distance", text: "1500 m", at: at)
        XCTAssertEqual(engine.logged["rx-row-erg"]?[1]?.completedDistance, "1500 m")
    }

    func testUnilateralTimedSidesAreStoredSeparately() {
        let engine = SessionEngine()
        let day = ProgramDay(
            id: "day",
            title: "Day",
            exercises: [
                ExercisePrescription(
                    id: "side-plank",
                    name: "Side plank",
                    sets: 1,
                    time: "0:30",
                    laterality: "unilateral"
                ),
            ]
        )
        engine.start(
            program: SavedProgram(id: "p", name: "P", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "a", clientId: "c", programId: "p", dayId: "day"),
            history: [],
            clientId: "c"
        )
        engine.editTime("0:30")
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.side, .other)
        engine.editTime("0:25")
        XCTAssertTrue(engine.logSet())
        let set = engine.logged["side-plank"]?[1]
        XCTAssertEqual(set?.firstSideTime, "0:30")
        XCTAssertEqual(set?.otherSideTime, "0:25")
        XCTAssertEqual(set?.completed, true)
    }

    func testBoxingClockUsesFifteenRoundsOf150With90SecondBreaks() {
        var session = BoxingSession(clock: BoxingDayClock(totalRounds: 15, roundSeconds: 150, breakSeconds: 90))
        session.start()
        XCTAssertEqual(session.secondsLeft, 150)
        session.completeCurrentRound()
        XCTAssertEqual(session.finishedRounds, 1)
        XCTAssertEqual(session.phase, "break")
        XCTAssertEqual(session.secondsLeft, 90)
        session.skipBreak()
        XCTAssertEqual(session.round, 2)
        XCTAssertEqual(session.phase, "work")
    }

    func testBoxingManualCompletionCountsOnlyFinishedRounds() {
        var session = BoxingSession(clock: BoxingDayClock(totalRounds: 15, roundSeconds: 150, breakSeconds: 90))
        session.start()
        session.completeCurrentRound()
        XCTAssertEqual(session.finishedRounds, 1)
        session.skipBreak()
        XCTAssertEqual(session.finishedRounds, 1)
    }

    func testProgramParserReadsTheRealBoxingClockKey() {
        let day = ProgramParser.day([
            "id": "box-day",
            "title": "Boxing",
            "kind": "committed",
            "boxing": ["totalRounds": 15, "roundSeconds": 150, "breakSeconds": 90],
            "exercises": [
                ["id": "drill", "name": "Single Arm", "sets": 3, "rounds": 1, "boxingDrill": true],
            ],
        ])
        XCTAssertEqual(day.boxing?.totalRounds, 15)
        XCTAssertEqual(day.boxing?.roundSeconds, 150)
        XCTAssertEqual(day.boxing?.breakSeconds, 90)
        XCTAssertEqual(day.exercises.first?.boxingDrill, true)
    }

    func testKgDisplayAndUnchangedEditKeepCanonicalPounds() {
        let prefs = WeightLoggingPrefs(unit: .kg)
        let entered = WorkoutRules.canonicalLbsToEntered(totalLbs: 135, prefs: prefs, kind: .barbell)
        let again = WorkoutRules.enteredToCanonicalLbs(entered: entered, prefs: prefs, kind: .barbell)
        XCTAssertEqual(again, 135, accuracy: 0.05)
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 135, unit: .kg), WorkoutRules.formatLoggedWeight(WorkoutRules.lbsToKg(135), unit: .kg))
        XCTAssertEqual(WorkoutRules.crownStep(field: "weight", prefs: WeightLoggingPrefs(), kind: .barbell, entered: 135), 5)
    }

    func testAddedToBarAndPerDumbbellRoundTrip() {
        let bar = WeightLoggingPrefs(barbell: .addedToBar, barWeightLb: 45)
        let entered = WorkoutRules.canonicalLbsToEntered(totalLbs: 135, prefs: bar, kind: .barbell)
        XCTAssertEqual(entered, 90)
        XCTAssertEqual(WorkoutRules.enteredToCanonicalLbs(entered: entered, prefs: bar, kind: .barbell), 135)
        XCTAssertEqual(WorkoutRules.weightInputLabel(prefs: bar, kind: .barbell), "Add (lbs)")
        let db = WeightLoggingPrefs(dumbbell: .perDumbbell)
        let each = WorkoutRules.canonicalLbsToEntered(totalLbs: 50, prefs: db, kind: .bilateralDumbbell)
        XCTAssertEqual(each, 25)
        XCTAssertEqual(WorkoutRules.enteredToCanonicalLbs(entered: each, prefs: db, kind: .bilateralDumbbell), 50)
        XCTAssertEqual(WorkoutRules.weightInputLabel(prefs: db, kind: .bilateralDumbbell), "Each (lbs)")
        let trap = WorkoutRules.loadKind(equipment: ["Trap bar"], name: "Trap bar deadlift", laterality: "bilateral")
        XCTAssertEqual(trap, .barbell)
        let ez = WeightLoggingPrefs(barbell: .addedToBar, ezBarWeightLb: 20)
        XCTAssertEqual(WorkoutRules.canonicalLbsToEntered(totalLbs: 40, prefs: ez, kind: .ezBar), 20)
    }

    func testCrownPreviewLogsTheShownPartner() {
        let engine = SampleData.startedEngine()
        engine.swipeToExercise(1)
        XCTAssertEqual(engine.currentExercise?.id, "rx-ohp")
        engine.setCrownPreview(true)
        XCTAssertEqual(engine.displayedExercise?.id, "rx-raise")
        engine.editReps(12)
        engine.editWeightLbs(15)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.logged["rx-raise"]?[1]?.firstSideReps, 12)
        XCTAssertNil(engine.logged["rx-ohp"]?[1])
    }

    func testThreeMemberSupersetAdvancesThroughEveryPartner() {
        let engine = SessionEngine()
        let day = ProgramDay(
            id: "ss",
            title: "SS",
            exercises: [
                ExercisePrescription(id: "a", name: "A", sets: 1, reps: 8, weight: "50", supersetId: "g"),
                ExercisePrescription(id: "b", name: "B", sets: 1, reps: 8, weight: "50", supersetId: "g"),
                ExercisePrescription(id: "c", name: "C", sets: 1, reps: 8, weight: "50", supersetId: "g"),
            ]
        )
        engine.start(
            program: SavedProgram(id: "p", name: "P", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "a1", clientId: "c", programId: "p", dayId: "ss"),
            history: [],
            clientId: "c"
        )
        engine.editReps(8)
        engine.editWeightLbs(50)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.currentExercise?.id, "b")
        engine.editReps(8)
        engine.editWeightLbs(50)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.currentExercise?.id, "c")
    }

    func testIncompleteLogDoesNotFinishTheDayAndOneCompletedSetDoes() {
        let days = [
            ProgramDay(id: "push", title: "Push", exercises: []),
            ProgramDay(id: "pull", title: "Pull", exercises: []),
        ]
        let incomplete = WorkoutLogEntry(
            id: "partial",
            date: "2026-12-30",
            programId: "prog",
            programName: "P",
            dayId: "push",
            dayTitle: "Push",
            exercises: [
                LoggedExercise(name: "Bench", sets: [LoggedSet(setNum: 1, completed: false)]),
            ],
            loggedAt: "2026-12-30T12:00:00Z"
        )
        XCTAssertTrue(CycleLogic.currentCycleCompletedDays(logs: [incomplete], programDays: days).isEmpty)
        let done = WorkoutLogEntry(
            id: "done",
            date: "2026-12-30",
            programId: "prog",
            programName: "P",
            dayId: "push",
            dayTitle: "Push",
            exercises: [
                LoggedExercise(name: "Bench", sets: [LoggedSet(setNum: 1, completedReps: 8, completedWeight: 135, completed: true)]),
            ],
            loggedAt: "2026-12-30T13:00:00Z"
        )
        let program = SavedProgram(id: "prog", name: "P", status: "active", programDays: days)
        XCTAssertEqual(CycleLogic.nextCommittedDay(program: program, logs: [done])?.id, "pull")
        let draft = SavedProgram(id: "old", name: "Old", status: "draft", programDays: days)
        XCTAssertNil(CycleLogic.nextCommittedDay(program: draft, logs: []))
    }

    func testOptionalDaysAreChoosableAndDoNotGateTheCycle() {
        let days = [
            ProgramDay(id: "push", title: "Push", exercises: []),
            ProgramDay(id: "walk", title: "Walk", exercises: [], suggested: true, countsTowardFive: false),
        ]
        let program = SavedProgram(id: "prog", name: "P", programDays: days)
        XCTAssertEqual(CycleLogic.choosableDays(program: program).map(\.id), ["push", "walk"])
        let walk = WorkoutLogEntry(
            id: "walk",
            date: "2026-12-30",
            programId: "prog",
            programName: "P",
            dayId: "walk",
            dayTitle: "Walk",
            exercises: [LoggedExercise(name: "Walk", sets: [LoggedSet(setNum: 1, completed: true)])]
        )
        XCTAssertEqual(CycleLogic.nextCommittedDay(program: program, logs: [walk])?.id, "push")
    }

    func testCarryOverPrefersExactSetBeforeClosestEarlier() {
        let vector = CarryOverVectors.extraSetPrefersExactThenClosest
        let hit = WorkoutRules.previousPerformance(
            logs: vector.logs,
            exercise: vector.exercise,
            setNum: vector.setNum,
            dayId: vector.dayId
        )
        XCTAssertEqual(hit?.reps, vector.reps)
        XCTAssertEqual(hit?.weight, vector.weight)
    }

    func testNewProgramExtraSetUsesClosestEarlierCompletedSet() {
        let vector = CarryOverVectors.newProgramAddsSet
        let hit = WorkoutRules.previousPerformance(
            logs: vector.logs,
            exercise: vector.exercise,
            setNum: vector.setNum,
            dayId: vector.dayId
        )
        XCTAssertEqual(hit?.reps, vector.reps)
        XCTAssertEqual(hit?.weight, vector.weight)
    }

    func testHandoffHistoryKeepsWatchCanonicalPounds() {
        let engine = SampleData.startedEngine()
        engine.editReps(10)
        engine.editWeightLbs(35)
        XCTAssertTrue(engine.logSet())
        let entry = engine.finish(early: true, heartRate: nil, calories: nil)
        XCTAssertEqual(entry?.id, engine.attempt?.id)
        XCTAssertEqual(entry?.exercises.first?.sets.first?.completedWeight, 35)
        XCTAssertNotNil(entry?.exercises.first?.sets.first?.setLoggedAt)
    }

    func testParserKeepsSideAndTimestampFieldsFromHistory() {
        let log = ProgramParser.log([
            "id": "hist",
            "date": "2026-12-30",
            "programId": "p",
            "programName": "P",
            "dayId": "d",
            "dayTitle": "D",
            "exercises": [[
                "name": "Raise",
                "sets": [[
                    "setNum": 1,
                    "completed": true,
                    "firstSideReps": 12,
                    "otherSideReps": 11,
                    "setLoggedAt": "2026-12-30T12:00:00.250Z",
                ]],
            ]],
        ])
        XCTAssertEqual(log?.exercises.first?.sets.first?.firstSideReps, 12)
        XCTAssertEqual(log?.exercises.first?.sets.first?.otherSideReps, 11)
        XCTAssertEqual(log?.exercises.first?.sets.first?.setLoggedAt, "2026-12-30T12:00:00.250Z")
    }

    private func sampleLog(id: String) -> WorkoutLogEntry {
        WorkoutLogEntry(
            id: id,
            date: "2026-12-30",
            programId: "prog",
            programName: "P",
            dayId: "push",
            dayTitle: "Push",
            exercises: [
                LoggedExercise(name: "Bench", sets: [LoggedSet(setNum: 1, completedReps: 8, completedWeight: 135, completed: true)]),
            ]
        )
    }

    private func op(exercise: String, set: Int) -> OutboxOp {
        OutboxOp(
            clientId: "client-a",
            date: "2026-12-30",
            dayId: "push",
            programId: "prog",
            exerciseId: exercise,
            setNum: set,
            field: "reps",
            value: 8,
            at: Date(),
            attemptId: "attempt-1"
        )
    }
}

final class FakeBackend: WatchBackend, @unchecked Sendable {
    var upsertOutcome: HTTPOutcome
    var finishOutcome: HTTPOutcome
    var upsertByExercise: [String: HTTPOutcome]
    var delayNanoseconds: UInt64
    private let lock = NSLock()
    private var _upserted: [String] = []
    private var _upsertCount = 0
    var upserted: [String] {
        lock.lock(); defer { lock.unlock() }
        return _upserted
    }
    var upsertCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _upsertCount
    }

    init(
        upsert: HTTPOutcome = .success,
        finish: HTTPOutcome = .success,
        upsertByExercise: [String: HTTPOutcome] = [:],
        delayNanoseconds: UInt64 = 0
    ) {
        self.upsertOutcome = upsert
        self.finishOutcome = finish
        self.upsertByExercise = upsertByExercise
        self.delayNanoseconds = delayNanoseconds
    }

    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws -> [String: Any]? {
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        lock.lock()
        _upsertCount += 1
        _upserted.append(op.exerciseId)
        lock.unlock()
        let outcome = upsertByExercise[op.exerciseId] ?? upsertOutcome
        if outcome != .success {
            throw BackendFailure(outcome: outcome)
        }
        return nil
    }

    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {
        if finishOutcome != .success {
            throw BackendFailure(outcome: finishOutcome)
        }
    }
}
