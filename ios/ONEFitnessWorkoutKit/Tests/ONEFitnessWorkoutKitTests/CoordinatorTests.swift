import XCTest
@testable import ONEFitnessWorkoutKit

private final class ScriptedBackend: WatchBackend, @unchecked Sendable {
    var delay: UInt64 = 0
    var onUpload: (() -> Void)?
    private let lock = NSLock()
    private(set) var finishes: [String] = []
    private(set) var ops: [Int] = []

    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        onUpload?()
        lock.lock()
        ops.append(op.setNum)
        lock.unlock()
    }

    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        onUpload?()
        lock.lock()
        finishes.append(entry.id)
        lock.unlock()
    }
}

final class CoordinatorTests: XCTestCase {
    private func token(sub: String) -> String {
        let payload = Data("{\"sub\":\"\(sub)\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "aaa.\(payload).sig"
    }

    private func log(_ id: String) -> WorkoutLogEntry {
        WorkoutLogEntry(id: id, date: "2026-12-30", programId: "p", programName: "P", dayId: "push", dayTitle: "Push", exercises: [])
    }

    private func op(set: Int) -> OutboxOp {
        OutboxOp(clientId: "client-a", date: "2026-12-30", dayId: "push", programId: "p", exerciseId: "bench", setNum: set, field: "reps", value: 8, at: Date(), attemptId: "attempt-a")
    }

    func testFinishQueuedDuringUploadStaysOnTheCoordinatorQueue() async {
        let backend = ScriptedBackend()
        backend.delay = 40_000_000
        let sync = WatchSyncCoordinator()
        sync.bind(clientId: "client-a", generation: 1, attemptId: "attempt-a")
        sync.enqueueFinish(log("finish-a"))
        backend.onUpload = { sync.enqueueFinish(self.log("finish-b")) }
        _ = await sync.flush(accessToken: "t", backend: backend, includeAttempt: false)
        XCTAssertEqual(sync.queue.finishes.map(\.id), ["finish-b"])
    }

    func testEditQueuedDuringFlushStaysOnTheCoordinatorQueue() async {
        let backend = ScriptedBackend()
        backend.delay = 40_000_000
        let sync = WatchSyncCoordinator()
        sync.bind(clientId: "client-a", generation: 1, attemptId: "attempt-a")
        sync.enqueue(op(set: 1))
        backend.onUpload = { sync.enqueue(self.op(set: 2)) }
        _ = await sync.flush(accessToken: "t", backend: backend, includeAttempt: false)
        XCTAssertEqual(sync.queue.ops.map(\.setNum), [2])
    }

    func testAccountSwitchDuringFlushDoesNotApplyTheOldReport() async {
        let backend = ScriptedBackend()
        backend.delay = 40_000_000
        let sync = WatchSyncCoordinator()
        sync.bind(clientId: "client-a", generation: 1, attemptId: "attempt-a")
        sync.enqueueFinish(log("finish-a"))
        backend.onUpload = {
            sync.bind(clientId: "client-b", generation: 2, attemptId: "")
            sync.enqueueFinish(self.log("finish-b"))
        }
        _ = await sync.flush(accessToken: "t", backend: backend, includeAttempt: false)
        XCTAssertEqual(sync.queue.clientId, "client-b")
        XCTAssertEqual(sync.queue.finishes.map(\.id), ["finish-b"])
    }

    func testAccountSwitchDuringIdentityAndLivePullRejectsTheOldResult() {
        let started = WatchAccount(clientId: "client-a", generation: 1, attemptId: "attempt-a")
        let afterSwitch = WatchAccount(clientId: "client-b", generation: 2, attemptId: "")
        XCTAssertFalse(WatchSyncCoordinator.acceptAsyncResult(started: started, current: afterSwitch))
        XCTAssertEqual(
            WatchSyncCoordinator.identityResult(
                clientId: "client-a",
                accessToken: token(sub: "client-a"),
                serverUserId: nil,
                transportFailed: true,
                authRejected: false
            ),
            .unavailable
        )
    }

    func testAttemptChangeMidFlightRejectsTheEarlierResult() {
        let started = WatchAccount(clientId: "client-a", generation: 1, attemptId: "attempt-a")
        let current = WatchAccount(clientId: "client-a", generation: 1, attemptId: "attempt-b")
        XCTAssertFalse(WatchSyncCoordinator.acceptAsyncResult(started: started, current: current))
    }

    func testForeignStartAndFinishMessagesAreRejected() {
        XCTAssertFalse(WatchSyncCoordinator.acceptMessage(senderClientId: "client-b", currentClientId: "client-a"))
        XCTAssertFalse(WatchSyncCoordinator.acceptMessage(senderClientId: "", currentClientId: "client-a"))
        XCTAssertTrue(WatchSyncCoordinator.acceptMessage(senderClientId: "client-a", currentClientId: "client-a"))
    }

    func testTokenSubjectMismatchIsRejected() {
        XCTAssertFalse(WatchSyncCoordinator.acceptAuth(clientId: "client-b", accessToken: token(sub: "client-a"), serverUserId: nil))
        XCTAssertTrue(WatchSyncCoordinator.acceptAuth(clientId: "client-a", accessToken: token(sub: "client-a"), serverUserId: "client-a"))
    }

    func testTransientIdentityFailureDoesNotSignOut() {
        XCTAssertEqual(
            WatchSyncCoordinator.identityResult(clientId: "client-a", accessToken: token(sub: "client-a"), serverUserId: nil, transportFailed: true, authRejected: false),
            .unavailable
        )
        XCTAssertEqual(
            WatchSyncCoordinator.identityResult(clientId: "client-a", accessToken: token(sub: "client-a"), serverUserId: "client-b", transportFailed: false, authRejected: false),
            .rejected
        )
    }

    func testUndoIsNotReversedByAStaleRemoteValue() {
        var engine = SessionEngine()
        let exercise = ExercisePrescription(id: "bench", name: "Bench", sets: 1, reps: 8)
        let day = ProgramDay(id: "push", title: "Push", exercises: [exercise])
        let program = SavedProgram(id: "prog", name: "P", programDays: [day])
        let attempt = WorkoutAttempt(id: "attempt-a", clientId: "client-a", programId: "prog", dayId: "push")
        engine.start(program: program, day: day, attempt: attempt, history: [], clientId: "client-a")
        engine.editReps(8)
        engine.editWeightLbs(135)
        XCTAssertTrue(engine.logSet())
        engine.undoLastSet(now: Date())
        engine.applyRemote(exerciseId: "bench", setNum: 1, field: "reps", value: 8, at: Date().addingTimeInterval(-30))
        XCTAssertNil(engine.logged["bench"]?[1]?.completedReps)
        let restored = engine.snapshot()
        var again = SessionEngine()
        again.restore(restored)
        again.applyRemote(exerciseId: "bench", setNum: 1, field: "reps", value: 8, at: Date().addingTimeInterval(-30))
        XCTAssertNil(again.logged["bench"]?[1]?.completedReps)
    }
}
