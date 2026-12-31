import XCTest
@testable import ONEFitnessWorkoutKit

private final class PathBackend: WatchBackend, @unchecked Sendable {
    var outcome: HTTPOutcome = .success
    var delay: UInt64 = 0
    var stored: [String: Any]?
    var onUpload: (() -> Void)?
    private(set) var sent: [OutboxOp] = []

    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws -> [String: Any]? {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        onUpload?()
        sent.append(op)
        if outcome != .success { throw BackendFailure(outcome: outcome) }
        return stored
    }

    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {}
}

final class WatchRuntimePathTests: XCTestCase {
    private func token(_ sub: String) -> String {
        let payload = Data("{\"sub\":\"\(sub)\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "aaa.\(payload).sig"
    }

    private func runtime(backend: PathBackend, storage: MemoryStorage = MemoryStorage(), health: MemoryHealthRecorder = MemoryHealthRecorder()) -> WatchRuntime {
        let runtime = WatchRuntime(storage: storage, backend: backend, health: health, token: { self.token("client-a") })
        runtime.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        let exercise = ExercisePrescription(id: "bench", name: "Bench", sets: 2, reps: 8)
        let day = ProgramDay(id: "push", title: "Push", exercises: [exercise])
        let program = SavedProgram(id: "p", name: "P", status: "active", programDays: [day])
        runtime.programs = [program]
        runtime.start(program: program, day: day, attemptId: "attempt-a")
        return runtime
    }

    func testRejectedOpStaysRejectedAfterRestart() async {
        let storage = MemoryStorage()
        let backend = PathBackend()
        backend.outcome = .rejected
        let first = runtime(backend: backend, storage: storage)
        first.engine.editReps(8)
        first.engine.editWeightLbs(40)
        XCTAssertTrue(first.engine.logSet())
        _ = await first.flush()
        XCTAssertTrue(first.engine.pendingOps.isEmpty)
        XCTAssertFalse(first.sync.queue.deadLetters.isEmpty)

        let restarted = WatchRuntime(storage: storage, backend: PathBackend(), health: MemoryHealthRecorder(), token: { self.token("client-a") })
        restarted.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        XCTAssertTrue(restarted.engine.pendingOps.isEmpty)
        XCTAssertTrue(restarted.sync.queue.ops.isEmpty)
        XCTAssertFalse(restarted.sync.queue.deadLetters.isEmpty)
        XCTAssertEqual(restarted.syncStatus, .heldChanges)
    }

    func testOpAddedDuringFlushSurvivesAndIsDrained() async throws {
        let backend = PathBackend()
        backend.delay = 30_000_000
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        async let first = runtime.flush()
        try await Task.sleep(nanoseconds: 10_000_000)
        runtime.engine.editReps(9)
        runtime.engine.editWeightLbs(45)
        XCTAssertTrue(runtime.engine.logSet())
        runtime.persist()
        _ = await first
        XCTAssertEqual(backend.sent.count, 4)
        XCTAssertEqual(Set(backend.sent.map { "\($0.setNum):\($0.field)" }), ["1:reps", "1:weight", "2:reps", "2:weight"])
        XCTAssertTrue(runtime.sync.queue.ops.isEmpty)
    }

    func testStaleAckDoesNotDropANewerEdit() async {
        let backend = PathBackend()
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        let first = runtime.engine.pendingOps
        runtime.engine.markSynced(sent: first)
        runtime.engine.editReps(10)
        runtime.engine.editWeightLbs(50)
        XCTAssertTrue(runtime.engine.logSet())
        runtime.engine.markSynced(sent: first)
        XCTAssertFalse(runtime.engine.pendingOps.isEmpty)
    }

    func testAccountSwitchDuringFlushDoesNotApplyOldAck() async {
        let backend = PathBackend()
        backend.delay = 30_000_000
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        backend.onUpload = {
            runtime.applyAuth(clientId: "client-b", accessToken: self.token("client-b"))
        }
        _ = await runtime.flush()
        XCTAssertEqual(runtime.clientId, "client-b")
        XCTAssertTrue(runtime.sync.queue.ops.isEmpty)
    }

    func testExpiredTokenKeepsTheOpQueued() async {
        let backend = PathBackend()
        backend.outcome = .unauthorized
        let runtime = runtime(backend: backend)
        runtime.engine.editReps(8)
        runtime.engine.editWeightLbs(40)
        XCTAssertTrue(runtime.engine.logSet())
        _ = await runtime.flush()
        XCTAssertFalse(runtime.sync.queue.ops.isEmpty)
        XCTAssertEqual(runtime.syncStatus, .actionRequired)
    }

    func testPhoneStartInitializesBoxingAndHealthActivity() {
        let health = MemoryHealthRecorder()
        let runtime = WatchRuntime(storage: MemoryStorage(), backend: PathBackend(), health: health, token: { self.token("client-a") })
        runtime.applyAuth(clientId: "client-a", accessToken: token("client-a"))
        let day = ProgramDay(
            id: "box",
            title: "Box",
            exercises: [ExercisePrescription(id: "jab", name: "Jab", sets: 1, reps: 0, rounds: 3, boxingDrill: true)],
            boxing: BoxingDayClock(totalRounds: 3, roundSeconds: 90, breakSeconds: 30)
        )
        let program = SavedProgram(id: "p", name: "P", status: "active", programDays: [day])
        runtime.programs = [program]
        runtime.applyRemoteStart(programId: "p", dayId: "box", attemptId: "attempt-box", senderClientId: "client-a")
        XCTAssertEqual(runtime.boxing?.clock.roundSeconds, 90)
        XCTAssertEqual(health.starts.last?.1, .boxing)
        runtime.health.end(attemptId: "attempt-box")
        runtime.health.end(attemptId: "attempt-box")
        XCTAssertEqual(health.recordedAttemptIds, ["attempt-box"])
        runtime.health.recover()
        XCTAssertEqual(health.recoveries, 1)
    }

    func testStoredConflictRowReplacesTheSubmittedValue() {
        let runtime = runtime(backend: PathBackend())
        runtime.applyStoredRow([
            "applied": false,
            "reps": 6,
            "weight": 35,
            "reps_at": "2026-12-30T12:00:00Z",
            "weight_at": "2026-12-30T12:00:00Z",
            "weight_cleared": true,
        ], submitted: OutboxOp(clientId: "client-a", date: "2026-12-30", dayId: "push", programId: "p", exerciseId: "bench", setNum: 1, field: "weight", value: 40, at: Date(), attemptId: "attempt-a"))
        XCTAssertEqual(runtime.engine.logged["bench"]?[1]?.completedReps, 6)
        XCTAssertNil(runtime.engine.logged["bench"]?[1]?.completedWeight)
    }

    func testMergeVectorsThroughTheEngine() throws {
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
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let older = item["older"] as! [String: Any]
            let newer = item["newer"] as! [String: Any]
            let engine = SessionEngine()
            let exercise = ExercisePrescription(id: "bench", name: "Bench", sets: 1, reps: 8)
            let day = ProgramDay(id: "push", title: "Push", exercises: [exercise])
            engine.start(program: SavedProgram(id: "p", name: "P", status: "active", programDays: [day]), day: day, attempt: WorkoutAttempt(id: "a", clientId: "c", programId: "p", dayId: "push"), history: [], clientId: "c")
            applyVector(older, to: engine)
            applyVector(newer, to: engine)
            let expect = item["expect"] as! [String: Any]
            if expect["completedReps"] is NSNull {
                XCTAssertNil(engine.logged["bench"]?[1]?.completedReps, item["name"] as! String)
            } else if let reps = expect["completedReps"] as? NSNumber {
                XCTAssertEqual(engine.logged["bench"]?[1]?.completedReps, reps.intValue, item["name"] as! String)
            }
            if expect["completedWeight"] is NSNull {
                XCTAssertNil(engine.logged["bench"]?[1]?.completedWeight, item["name"] as! String)
            } else if let weight = expect["completedWeight"] as? NSNumber {
                XCTAssertEqual(engine.logged["bench"]?[1]?.completedWeight, weight.doubleValue, item["name"] as! String)
            }
        }
    }

    private func applyVector(_ raw: [String: Any], to engine: SessionEngine) {
        let cleared = (raw["clearedFields"] as? [String]) ?? []
        if let at = WatchTimestamp.date(from: raw["repsAt"] ?? raw["setLoggedAt"]) {
            engine.applyRemote(exerciseId: "bench", setNum: 1, field: "reps", value: cleared.contains("completedReps") ? nil : (raw["completedReps"] as? NSNumber)?.doubleValue, at: at)
        }
        if let at = WatchTimestamp.date(from: raw["weightAt"] ?? raw["setLoggedAt"]) {
            engine.applyRemote(exerciseId: "bench", setNum: 1, field: "weight", value: cleared.contains("completedWeight") ? nil : (raw["completedWeight"] as? NSNumber)?.doubleValue, at: at)
        }
    }
}
