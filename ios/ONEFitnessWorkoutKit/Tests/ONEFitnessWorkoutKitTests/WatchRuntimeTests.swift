import XCTest
@testable import ONEFitnessWorkoutKit

private final class RecordingBackend: WatchBackend, @unchecked Sendable {
    var outcome: HTTPOutcome = .success
    var stored: [String: Any]?
    private(set) var sent: [OutboxOp] = []

    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws -> [String: Any]? {
        sent.append(op)
        if outcome != .success { throw BackendFailure(outcome: outcome) }
        return stored
    }

    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {}
}

final class WatchRuntimeTests: XCTestCase {
    private func started() -> SessionEngine {
        let engine = SessionEngine()
        let exercise = ExercisePrescription(id: "bench", name: "Bench", sets: 1, reps: 8)
        let day = ProgramDay(id: "push", title: "Push", exercises: [exercise])
        let program = SavedProgram(id: "p", name: "P", status: "active", programDays: [day])
        engine.start(
            program: program,
            day: day,
            attempt: WorkoutAttempt(id: "attempt-a", clientId: "client-a", programId: "p", dayId: "push"),
            history: [],
            clientId: "client-a"
        )
        return engine
    }

    func testRevisionDoesNotRestartAfterAck() {
        let engine = started()
        engine.editReps(8)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet())
        let first = engine.pendingOps.first { $0.field == "reps" }!
        engine.markSynced(sent: [first])
        engine.editReps(9)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet())
        let second = engine.pendingOps.first { $0.field == "reps" }!
        XCTAssertNotEqual(second.opId, first.opId)
        XCTAssertGreaterThan(second.revision, first.revision)
    }

    func testStaleAckDoesNotRemoveNewerRevision() {
        let engine = started()
        engine.editReps(8)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet())
        let first = engine.pendingOps.first { $0.field == "reps" }!
        engine.editReps(10)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet())
        engine.markSynced(sent: [first])
        XCTAssertTrue(engine.pendingOps.contains { $0.field == "reps" && $0.value == 10 })
    }

    func testRejectedOpLeavesEngineAndOutbox() async {
        let engine = started()
        engine.editReps(8)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet())
        var queue = OutboxQueue(clientId: "client-a")
        queue.absorbEngine(engine.pendingOps, issued: engine.issuedRevision, highWater: engine.revisionHighWater)
        let backend = RecordingBackend()
        backend.outcome = .rejected
        let sync = WatchSyncCoordinator()
        sync.bind(clientId: "client-a", generation: 1, attemptId: "attempt-a", restored: queue)
        let report = await sync.flush(accessToken: "t", backend: backend, includeAttempt: true)
        engine.dropRejected(sync.queue.deadLetters.compactMap(\.op))
        XCTAssertGreaterThan(report.quarantined, 0)
        XCTAssertTrue(engine.pendingOps.isEmpty)
        XCTAssertTrue(sync.queue.ops.isEmpty)
        XCTAssertFalse(sync.queue.deadLetters.isEmpty)
    }

    func testPersistDoesNotResurrectQuarantinedOp() {
        let engine = started()
        engine.editReps(8)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet())
        let rejected = engine.pendingOps
        var queue = OutboxQueue(clientId: "client-a")
        for op in rejected { queue.quarantine(op: op, reason: "rejected") }
        engine.dropRejected(rejected)
        queue.absorbEngine(engine.pendingOps, issued: engine.issuedRevision, highWater: engine.revisionHighWater)
        XCTAssertTrue(queue.ops.isEmpty)
        XCTAssertEqual(queue.deadLetters.count, rejected.count)
    }

    func testParserAndEngineKeepFieldStampsAndClears() {
        let parsed = ProgramParser.log([
            "id": "log-a",
            "exercises": [[
                "name": "Bench",
                "sets": [[
                    "setNum": 1,
                    "completed": false,
                    "repsAt": "2026-12-30T12:00:00Z",
                    "weightAt": "2026-12-30T12:00:01Z",
                    "clearedFields": ["completedWeight"],
                ]],
            ]],
        ])
        let set = parsed?.exercises.first?.sets.first
        XCTAssertEqual(set?.repsAt, "2026-12-30T12:00:00Z")
        XCTAssertEqual(set?.clearedFields, ["completedWeight"])

        let engine = started()
        let at = Date()
        engine.applyRemote(exerciseId: "bench", setNum: 1, field: "weight", value: nil, at: at)
        XCTAssertNil(engine.logged["bench"]?[1]?.completedWeight)
        XCTAssertEqual(engine.logged["bench"]?[1]?.clearedFields, ["completedWeight"])
        XCTAssertNotNil(engine.logged["bench"]?[1]?.weightAt)
    }

    func testStaleRemoteDoesNotReviveUndoClear() {
        let engine = started()
        engine.editReps(8)
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet())
        let loggedAt = Date()
        engine.undoLastSet(now: loggedAt.addingTimeInterval(5))
        engine.applyRemote(exerciseId: "bench", setNum: 1, field: "weight", value: 40, at: loggedAt)
        XCTAssertNil(engine.logged["bench"]?[1]?.completedWeight)
        XCTAssertTrue(engine.logged["bench"]?[1]?.clearedFields.contains("completedWeight") == true)
    }

    func testUpsertAppliesAuthoritativeServerRow() {
        let engine = started()
        let row = LiveSetRow.parse([
            "exercise_name": "bench",
            "set_num": 1,
            "reps": 6,
            "weight": 35,
            "reps_at": "2026-12-30T12:00:00Z",
            "weight_at": "2026-12-30T12:00:00Z",
            "weight_cleared": true,
        ])!
        LiveReconcile.apply(row: row, to: engine, exerciseId: "bench")
        XCTAssertEqual(engine.logged["bench"]?[1]?.completedReps, 6)
        XCTAssertNil(engine.logged["bench"]?[1]?.completedWeight)
    }

    func testPhoneStartBoxingClockComesFromTheDay() {
        let runtime = WatchRuntime(
            storage: MemoryStorage(),
            backend: RecordingBackend(),
            health: MemoryHealthRecorder(),
            token: { "aaa.\(Data("{\"sub\":\"client-a\"}".utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")).sig" }
        )
        let payload = Data("{\"sub\":\"client-a\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        runtime.applyAuth(clientId: "client-a", accessToken: "aaa.\(payload).sig")
        let clock = BoxingDayClock(totalRounds: 3, roundSeconds: 90, breakSeconds: 30)
        let day = ProgramDay(id: "box", title: "Box", exercises: [
            ExercisePrescription(id: "drill", name: "Jab", sets: 1, reps: 0, rounds: 3, boxingDrill: true),
        ], boxing: clock)
        runtime.programs = [SavedProgram(id: "p", name: "P", status: "active", programDays: [day])]
        runtime.applyRemoteStart(programId: "p", dayId: "box", attemptId: "attempt-box", senderClientId: "client-a")
        XCTAssertEqual(runtime.boxing?.clock.roundSeconds, 90)
        XCTAssertEqual(runtime.engine.attempt?.id, "attempt-box")
        XCTAssertEqual(WorkoutRules.logKind(day.exercises[0]), .boxing)
    }
}
