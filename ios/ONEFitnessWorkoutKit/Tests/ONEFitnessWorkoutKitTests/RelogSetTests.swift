import XCTest
@testable import ONEFitnessWorkoutKit

final class RelogSetTests: XCTestCase {
    private func engine() -> SessionEngine {
        let bench = ExercisePrescription(id: "bench", name: "Bench", sets: 3, reps: 8, weight: "40", rest: "90")
        let row = ExercisePrescription(id: "row", name: "Row", sets: 2, reps: 8, weight: "50", rest: "90")
        let day = ProgramDay(id: "push", title: "Push", exercises: [bench, row])
        let program = SavedProgram(id: "p", name: "P", status: "active", programDays: [day])
        let engine = SessionEngine()
        engine.start(
            program: program,
            day: day,
            attempt: WorkoutAttempt(id: "attempt-a", clientId: "client-a", programId: "p", dayId: "push"),
            history: [],
            clientId: "client-a"
        )
        engine.logDate = "2026-12-31"
        return engine
    }

    private func log(_ engine: SessionEngine, reps: Int, weight: Double, now: Date) {
        engine.editReps(reps)
        engine.editWeightLbs(weight)
        XCTAssertTrue(engine.logSet(now: now))
    }

    func testSwipeBackFromRestOpensJustLoggedSet() {
        let engine = engine()
        let now = Date(timeIntervalSince1970: 1_788_100_000)
        log(engine, reps: 8, weight: 40, now: now)
        XCTAssertTrue(engine.showsRestScreen)
        XCTAssertEqual(engine.setNum, 2)

        engine.swipeBy(-1)
        XCTAssertTrue(engine.reviewingLoggedSet)
        XCTAssertFalse(engine.showsRestScreen)
        XCTAssertEqual(engine.setNum, 1)
        XCTAssertEqual(engine.currentDraft().reps, 8)
        XCTAssertEqual(engine.currentDraft().weightLbs, 40)
        XCTAssertFalse(engine.reviewValuesDifferFromLogged)
        XCTAssertTrue(engine.restRunning)
    }

    func testSwipeBackWalksEarlierSetsThenPreviousExercise() {
        let engine = engine()
        let now = Date(timeIntervalSince1970: 1_788_100_100)
        log(engine, reps: 8, weight: 40, now: now)
        engine.skipRest()
        log(engine, reps: 7, weight: 40, now: now.addingTimeInterval(10))
        engine.skipRest()
        log(engine, reps: 6, weight: 40, now: now.addingTimeInterval(20))
        XCTAssertEqual(engine.currentExercise?.id, "row")

        engine.swipeBy(-1)
        XCTAssertEqual(engine.currentExercise?.id, "bench")
        XCTAssertEqual(engine.setNum, 3)
        engine.swipeBy(-1)
        XCTAssertEqual(engine.setNum, 2)
        engine.swipeBy(-1)
        XCTAssertEqual(engine.setNum, 1)
        engine.swipeBy(1)
        XCTAssertEqual(engine.setNum, 2)
        engine.swipeBy(1)
        XCTAssertEqual(engine.setNum, 3)
        engine.swipeBy(1)
        XCTAssertFalse(engine.reviewingLoggedSet)
        XCTAssertEqual(engine.currentExercise?.id, "row")
        XCTAssertEqual(engine.setNum, 1)
    }

    func testRelogUpdatesSameSetWithoutDuplicateOrNewRest() {
        let engine = engine()
        let t1 = Date(timeIntervalSince1970: 1_788_100_200)
        let t2 = t1.addingTimeInterval(20)
        log(engine, reps: 8, weight: 40, now: t1)
        let restEnds = engine.restEndsAt
        let completedBefore = engine.logged["bench"]?.values.filter(\.completed).count
        engine.swipeBy(-1)
        engine.editReps(10)
        engine.editWeightLbs(45)
        XCTAssertTrue(engine.logSet(now: t2))

        XCTAssertEqual(engine.logged["bench"]?.count, 1)
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedReps, 10)
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedWeight, 45)
        XCTAssertEqual(engine.logged["bench"]?.values.filter(\.completed).count, completedBefore)
        XCTAssertTrue(engine.restRunning)
        XCTAssertEqual(engine.restEndsAt, restEnds)
        XCTAssertTrue(engine.showsRestScreen)
        XCTAssertEqual(engine.setNum, 2)
        XCTAssertFalse(engine.reviewingLoggedSet)

        let repsOp = engine.pendingOps.last { $0.exerciseId == "bench" && $0.setNum == 1 && $0.field == "reps" }
        let weightOp = engine.pendingOps.last { $0.exerciseId == "bench" && $0.setNum == 1 && $0.field == "weight" }
        XCTAssertEqual(repsOp?.value, 10)
        XCTAssertEqual(weightOp?.value, 45)
        XCTAssertEqual(repsOp?.attemptId, "attempt-a")
        XCTAssertGreaterThan(repsOp?.revision ?? 0, 1)
    }

    func testRelogQueuesOfflineAndSurvivesRestore() {
        let engine = engine()
        let t1 = Date(timeIntervalSince1970: 1_788_100_300)
        log(engine, reps: 8, weight: 40, now: t1)
        engine.markSynced()
        engine.swipeBy(-1)
        engine.editReps(9)
        engine.editWeightLbs(42.5)
        XCTAssertTrue(engine.logSet(now: t1.addingTimeInterval(5)))
        XCTAssertEqual(engine.pendingOps.filter { $0.setNum == 1 && $0.exerciseId == "bench" }.count, 2)
        XCTAssertEqual(engine.syncStatus, .pendingSync)

        let restored = SessionEngine()
        restored.restore(engine.snapshot())
        XCTAssertEqual(restored.logged["bench"]?[1]?.completedReps, 9)
        XCTAssertEqual(restored.logged["bench"]?[1]?.completedWeight, 42.5)
        XCTAssertEqual(restored.logged["bench"]?.values.filter(\.completed).count, 1)
        XCTAssertTrue(restored.pendingOps.contains { $0.field == "reps" && $0.value == 9 && $0.setNum == 1 })
        XCTAssertTrue(restored.restRunning)
    }

    func testUnchangedLoggedSetDoesNotRelogOrQueueAnEdit() {
        let engine = engine()
        let now = Date(timeIntervalSince1970: 1_788_100_450)
        log(engine, reps: 8, weight: 40, now: now)
        engine.markSynced()
        engine.swipeBy(-1)
        XCTAssertFalse(engine.reviewValuesDifferFromLogged)
        XCTAssertFalse(engine.logSet(now: now.addingTimeInterval(4)))
        XCTAssertTrue(engine.reviewingLoggedSet)
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedReps, 8)
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedWeight, 40)
        XCTAssertTrue(engine.pendingOps.isEmpty)

        engine.editReps(10)
        XCTAssertTrue(engine.reviewValuesDifferFromLogged)
        engine.editReps(8)
        XCTAssertFalse(engine.reviewValuesDifferFromLogged)
        engine.editWeightLbs(45)
        XCTAssertTrue(engine.reviewValuesDifferFromLogged)
        engine.editWeightLbs(40)
        XCTAssertFalse(engine.reviewValuesDifferFromLogged)
        XCTAssertFalse(engine.logSet(now: now.addingTimeInterval(6)))
        XCTAssertTrue(engine.pendingOps.isEmpty)
        XCTAssertTrue(engine.restRunning)
    }

    func testUnsavedPastEditIsDiscardedWhenLeavingTheSet() {
        let engine = engine()
        let now = Date(timeIntervalSince1970: 1_788_100_420)
        log(engine, reps: 8, weight: 40, now: now)
        engine.markSynced()
        engine.swipeBy(-1)
        engine.editReps(12)
        engine.editWeightLbs(55)
        XCTAssertTrue(engine.reviewValuesDifferFromLogged)

        engine.swipeBy(1)
        XCTAssertFalse(engine.awayFromLive)
        XCTAssertEqual(engine.setNum, 2)
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedReps, 8)
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedWeight, 40)
        XCTAssertTrue(engine.pendingOps.isEmpty)

        engine.swipeBy(-1)
        XCTAssertEqual(engine.currentDraft().reps, 8)
        XCTAssertEqual(engine.currentDraft().weightLbs, 40)
        XCTAssertFalse(engine.reviewValuesDifferFromLogged)
    }

    func testChangingBackThenLeavingKeepsTheLoggedSet() {
        let engine = engine()
        let now = Date(timeIntervalSince1970: 1_788_100_430)
        log(engine, reps: 8, weight: 40, now: now)
        engine.markSynced()
        engine.swipeBy(-1)
        engine.editReps(12)
        engine.editReps(8)
        engine.editWeightLbs(40)
        XCTAssertFalse(engine.reviewValuesDifferFromLogged)

        engine.swipeBy(1)
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedReps, 8)
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedWeight, 40)
        XCTAssertTrue(engine.pendingOps.isEmpty)
        engine.swipeBy(-1)
        XCTAssertEqual(engine.currentDraft().reps, 8)
        XCTAssertEqual(engine.currentDraft().weightLbs, 40)
    }

    func testSwipeForwardFromCurrentSetGoesToNextExercise() {
        let engine = engine()
        log(engine, reps: 8, weight: 40, now: Date(timeIntervalSince1970: 1_788_100_440))
        engine.skipRest()
        XCTAssertEqual(engine.currentExercise?.id, "bench")
        XCTAssertEqual(engine.setNum, 2)

        engine.swipeBy(1)
        XCTAssertEqual(engine.currentExercise?.id, "row")
        XCTAssertFalse(engine.awayFromLive)

        engine.swipeBy(-1)
        XCTAssertEqual(engine.currentExercise?.id, "bench")
        XCTAssertEqual(engine.setNum, 3)
        engine.swipeBy(-1)
        XCTAssertEqual(engine.setNum, 2)
        engine.swipeBy(1)
        XCTAssertEqual(engine.setNum, 3)
        engine.swipeBy(1)
        XCTAssertEqual(engine.currentExercise?.id, "row")
        XCTAssertEqual(engine.setNum, 1)
        XCTAssertFalse(engine.awayFromLive)
    }

    func testRelogRejectedWhenWorkoutIsNotActive() {
        let engine = engine()
        log(engine, reps: 8, weight: 40, now: Date(timeIntervalSince1970: 1_788_100_400))
        engine.swipeBy(-1)
        engine.requestFinish()
        engine.editReps(12)
        XCTAssertFalse(engine.logSet())
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedReps, 8)
    }

    func testSwipeBackFromLiveSetOpensJustLoggedSet() {
        let engine = engine()
        log(engine, reps: 8, weight: 40, now: Date(timeIntervalSince1970: 1_788_100_500))
        engine.skipRest()
        XCTAssertEqual(engine.setNum, 2)
        XCTAssertFalse(engine.showsRestScreen)

        engine.swipeBy(-1)
        XCTAssertTrue(engine.reviewingLoggedSet)
        XCTAssertEqual(engine.setNum, 1)
        XCTAssertEqual(engine.currentDraft().reps, 8)
        engine.swipeBy(1)
        XCTAssertFalse(engine.reviewingLoggedSet)
        XCTAssertEqual(engine.setNum, 2)
    }

    func testUnilateralRelogKeepsBothSidesOnTheSameSet() {
        let engine = SessionEngine()
        let raise = ExercisePrescription(id: "raise", name: "Raise", sets: 2, reps: 10, weight: "20", rest: "60", laterality: "unilateral")
        let day = ProgramDay(id: "push", title: "Push", exercises: [raise])
        engine.start(
            program: SavedProgram(id: "p", name: "P", status: "active", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "attempt-a", clientId: "client-a", programId: "p", dayId: "push"),
            history: [],
            clientId: "client-a"
        )
        let now = Date(timeIntervalSince1970: 1_788_100_600)
        engine.editReps(10)
        engine.editWeightLbs(20)
        XCTAssertTrue(engine.logSet(now: now))
        engine.editReps(9)
        engine.editWeightLbs(20)
        XCTAssertTrue(engine.logSet(now: now))
        XCTAssertEqual(engine.logged["raise"]?[1]?.firstSideReps, 10)
        XCTAssertEqual(engine.logged["raise"]?[1]?.otherSideReps, 9)

        engine.swipeBy(-1)
        XCTAssertTrue(engine.reviewingLoggedSet)
        XCTAssertEqual(engine.side, .first)
        XCTAssertEqual(engine.currentDraft().reps, 10)
        engine.editReps(12)
        XCTAssertTrue(engine.logSet(now: now.addingTimeInterval(8)))
        XCTAssertTrue(engine.reviewingLoggedSet)
        XCTAssertEqual(engine.side, .other)
        XCTAssertEqual(engine.currentDraft().reps, 9)
        engine.editReps(11)
        XCTAssertTrue(engine.logSet(now: now.addingTimeInterval(12)))

        XCTAssertEqual(engine.logged["raise"]?.count, 1)
        XCTAssertEqual(engine.logged["raise"]?[1]?.firstSideReps, 12)
        XCTAssertEqual(engine.logged["raise"]?[1]?.otherSideReps, 11)
        XCTAssertEqual(engine.logged["raise"]?[1]?.completedReps, 11)
        XCTAssertEqual(engine.logged["raise"]?.values.filter(\.completed).count, 1)
        XCTAssertFalse(engine.reviewingLoggedSet)
        XCTAssertEqual(engine.setNum, 2)
    }

    func testRelogFlushSendsEditOfTheSameSet() async {
        let backend = RelogBackend()
        let runtime = WatchRuntime(storage: MemoryStorage(), backend: backend, health: MemoryHealthRecorder(), token: { Self.token("client-a") })
        runtime.applyAuth(clientId: "client-a", accessToken: Self.token("client-a"))
        let bench = ExercisePrescription(id: "bench", name: "Bench", sets: 3, reps: 8, weight: "40", rest: "90")
        let day = ProgramDay(id: "push", title: "Push", exercises: [bench])
        let program = SavedProgram(id: "p", name: "P", status: "active", programDays: [day])
        runtime.programs = [program]
        runtime.start(program: program, day: day, attemptId: "attempt-a")
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet(now: Date(timeIntervalSince1970: 1_788_100_700)))
        _ = await runtime.flushUntilIdle()
        backend.sent.removeAll()

        runtime.engine.swipeBy(-1)
        runtime.engine.editReps(10)
        runtime.engine.editWeightLbs(45)
        XCTAssertTrue(runtime.engine.logSet(now: Date(timeIntervalSince1970: 1_788_100_720)))
        runtime.persist()
        XCTAssertEqual(runtime.sync.queue.ops.filter { $0.setNum == 1 && $0.exerciseId == "bench" }.count, 2)

        _ = await runtime.flushUntilIdle()
        let reps = backend.sent.filter { $0.field == "reps" && $0.setNum == 1 }
        let weight = backend.sent.filter { $0.field == "weight" && $0.setNum == 1 }
        XCTAssertEqual(reps.last?.value, 10)
        XCTAssertEqual(weight.last?.value, 45)
        XCTAssertEqual(reps.last?.attemptId, "attempt-a")
        XCTAssertEqual(runtime.engine.logged["bench"]?.count, 1)
        XCTAssertTrue(backend.calls.contains("watch_upsert_own_set"))
        XCTAssertTrue(runtime.sync.queue.ops.isEmpty)
    }

    func testOfflineRelogStaysQueuedAcrossRestore() {
        let storage = MemoryStorage()
        let backend = RelogBackend()
        backend.outcome = .network
        let runtime = WatchRuntime(storage: storage, backend: backend, health: MemoryHealthRecorder(), token: { Self.token("client-a") })
        runtime.applyAuth(clientId: "client-a", accessToken: Self.token("client-a"))
        let bench = ExercisePrescription(id: "bench", name: "Bench", sets: 3, reps: 8, weight: "40", rest: "90")
        let day = ProgramDay(id: "push", title: "Push", exercises: [bench])
        let program = SavedProgram(id: "p", name: "P", status: "active", programDays: [day])
        runtime.programs = [program]
        runtime.start(program: program, day: day, attemptId: "attempt-a")
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet(now: Date(timeIntervalSince1970: 1_788_100_800)))
        runtime.engine.swipeBy(-1)
        runtime.engine.editReps(9)
        runtime.engine.editWeightLbs(42.5)
        XCTAssertTrue(runtime.engine.logSet(now: Date(timeIntervalSince1970: 1_788_100_810)))
        runtime.persist()

        let restored = WatchRuntime(storage: storage, backend: backend, health: MemoryHealthRecorder(), token: { Self.token("client-a") })
        restored.applyAuth(clientId: "client-a", accessToken: Self.token("client-a"))
        restored.restore()
        XCTAssertEqual(restored.engine.logged["bench"]?[1]?.completedReps, 9)
        XCTAssertEqual(restored.engine.logged["bench"]?[1]?.completedWeight, 42.5)
        XCTAssertEqual(restored.engine.logged["bench"]?.values.filter(\.completed).count, 1)
        XCTAssertTrue(restored.sync.queue.ops.contains { $0.field == "reps" && $0.value == 9 && $0.setNum == 1 })
        XCTAssertTrue(restored.sync.queue.ops.contains { $0.field == "weight" && $0.value == 42.5 && $0.setNum == 1 })
    }

    private static func token(_ sub: String) -> String {
        let payload = Data("{\"sub\":\"\(sub)\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "aaa.\(payload).sig"
    }
}

private final class RelogBackend: WatchBackend, @unchecked Sendable {
    var outcome: HTTPOutcome = .success
    var sent: [OutboxOp] = []
    var calls: [String] = []

    func openAttempt(clientId: String, date: String, dayId: String, accessToken: String) async throws -> String {
        calls.append("watch_open_attempt")
        return ""
    }

    func startAttempt(clientId: String, date: String, dayId: String, programId: String, attemptId: String, accessToken: String) async throws -> String {
        calls.append("watch_start_attempt")
        return attemptId
    }

    func endAttempt(attemptId: String, accessToken: String) async throws {
        calls.append("watch_end_attempt")
    }

    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws -> [String: Any]? {
        calls.append("watch_upsert_own_set")
        sent.append(op)
        if outcome != .success { throw BackendFailure(outcome: outcome) }
        return nil
    }

    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {}

    func loadLiveSets(clientId: String, dayId: String, programId: String, date: String, accessToken: String) async throws -> [[String: Any]] {
        []
    }
}
