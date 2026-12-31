import XCTest
@testable import ONEFitnessWorkoutKit

private final class ScriptedBackend: WatchBackend, @unchecked Sendable {
    var delay: UInt64 = 0
    var onUpload: (() -> Void)?
    private let lock = NSLock()
    private(set) var finishes: [String] = []
    private(set) var ops: [Int] = []

    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws -> [String: Any]? {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        onUpload?()
        lock.lock()
        ops.append(op.setNum)
        lock.unlock()
        return nil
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
        let cleared = WatchAccount(clientId: "client-a", generation: 1, attemptId: "")
        XCTAssertFalse(WatchSyncCoordinator.acceptAsyncResult(started: started, current: cleared))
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

    func testRestoreBindsAccountBeforeLoadingTheDurableQueue() {
        let storage = MemoryStorage()
        let vault = AccountVault(storage: storage)
        var queue = OutboxQueue(clientId: "client-a")
        queue.enqueueFinish(log("finish-1"))
        queue.enqueueFinish(log("finish-2"))
        vault.saveOutbox(queue)
        vault.saveClientId("client-a")
        let sync = WatchSyncCoordinator()
        sync.restore(vault: vault, generation: 1)
        XCTAssertEqual(sync.account.clientId, "client-a")
        XCTAssertEqual(sync.queue.finishes.map(\.id), ["finish-1", "finish-2"])
        XCTAssertEqual(sync.syncStatus, .pendingSync)
    }

    func testOlderFinishAckDoesNotDropANewerRevision() async {
        let backend = ScriptedBackend()
        backend.delay = 40_000_000
        let sync = WatchSyncCoordinator()
        sync.bind(clientId: "client-a", generation: 1, attemptId: "attempt-a")
        sync.enqueueFinish(log("finish-a"))
        backend.onUpload = {
            sync.enqueueFinish(self.log("finish-a"))
        }
        _ = await sync.flush(accessToken: "t", backend: backend, includeAttempt: true)
        XCTAssertEqual(sync.queue.finishes.map(\.id), ["finish-a"])
        XCTAssertEqual(sync.queue.finishes.first?.revision, 2)
    }

    func testRestartKeepsTwoUnsentFinishes() {
        let storage = MemoryStorage()
        let vault = AccountVault(storage: storage)
        let first = WatchSyncCoordinator()
        first.restore(vault: vault, generation: 1)
        first.bind(clientId: "client-a", generation: 1, attemptId: "a1")
        vault.saveClientId("client-a")
        first.enqueueFinish(log("one"))
        first.enqueueFinish(log("two"))
        let second = WatchSyncCoordinator()
        second.restore(vault: vault, generation: 2)
        XCTAssertEqual(Set(second.queue.finishes.map(\.id)), Set(["one", "two"]))
    }

    func testPendingStartIsBoundToAccountAndGeneration() {
        let sync = WatchSyncCoordinator()
        sync.bind(clientId: "client-a", generation: 3, attemptId: "")
        sync.rememberPendingStart(PendingStart(programId: "p", dayId: "d", attemptId: "att", clientId: "client-a", generation: 3))
        XCTAssertNil(sync.takePendingStart(clientId: "client-b", generation: 3))
        let taken = sync.takePendingStart(clientId: "client-a", generation: 3)
        XCTAssertEqual(taken?.attemptId, "att")
    }

    func testBackoffGrowsForRateLimits() {
        XCTAssertEqual(OutboxFlusher.backoffSeconds(attempt: 1), 2)
        XCTAssertEqual(OutboxFlusher.backoffSeconds(attempt: 3), 8)
        XCTAssertEqual(HTTPOutcome.classify(status: 429, body: "slow down"), .server)
        XCTAssertTrue(HTTPOutcome.classify(status: 429, body: "").shouldRetry)
    }

    func testEarlyEmptyFlushReturnWakesTheNextWaiter() async {
        let backend = ScriptedBackend()
        backend.delay = 40_000_000
        let flusher = OutboxFlusher()
        var queue = OutboxQueue(clientId: "client-a")
        queue.enqueue(op(set: 1))
        let snapshot = queue
        let finished = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                async let first = flusher.flush(queue: snapshot, accessToken: "t", backend: backend, includeAttempt: true)
                try? await Task.sleep(nanoseconds: 10_000_000)
                async let second = flusher.flush(queue: snapshot, accessToken: "t", backend: backend, includeAttempt: true)
                async let third = flusher.flush(queue: snapshot, accessToken: "t", backend: backend, includeAttempt: true)
                _ = await (first, second, third)
                return true
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
        XCTAssertTrue(finished, "third waiter stayed suspended after an empty early return")
        XCTAssertEqual(backend.ops, [1])
    }

    func testOverlappingFlushSendsANewerOpInsteadOfAStaleReport() async {
        let backend = ScriptedBackend()
        backend.delay = 40_000_000
        let flusher = OutboxFlusher()
        var firstQueue = OutboxQueue(clientId: "client-a")
        firstQueue.enqueue(op(set: 1))
        var secondQueue = firstQueue
        secondQueue.enqueue(op(set: 2))
        async let first = flusher.flush(queue: firstQueue, accessToken: "t", backend: backend, includeAttempt: true)
        try? await Task.sleep(nanoseconds: 10_000_000)
        async let second = flusher.flush(queue: secondQueue, accessToken: "t", backend: backend, includeAttempt: true)
        _ = await (first, second)
        XCTAssertEqual(backend.ops, [1, 2])
    }

    func testThreeOverlappingFlushesSendEachFinishOnce() async {
        let backend = ScriptedBackend()
        backend.delay = 50_000_000
        let sync = WatchSyncCoordinator()
        sync.bind(clientId: "client-a", generation: 1, attemptId: "attempt-a")
        sync.enqueueFinish(log("finish-a"))
        async let first = sync.flush(accessToken: "t", backend: backend, includeAttempt: true)
        async let second = sync.flush(accessToken: "t", backend: backend, includeAttempt: true)
        async let third = sync.flush(accessToken: "t", backend: backend, includeAttempt: true)
        _ = await (first, second, third)
        XCTAssertEqual(backend.finishes, ["finish-a"])
        XCTAssertTrue(sync.queue.finishes.isEmpty)
    }

    func testFlushAckSurvivesLeavingSummary() async {
        let backend = ScriptedBackend()
        backend.delay = 40_000_000
        let sync = WatchSyncCoordinator()
        sync.bind(clientId: "client-a", generation: 1, attemptId: "attempt-a")
        sync.enqueueFinish(log("finish-a"))
        backend.onUpload = {
            sync.bind(clientId: "client-a", generation: 1, attemptId: "")
        }
        _ = await sync.flush(accessToken: "t", backend: backend, includeAttempt: true)
        XCTAssertTrue(sync.queue.finishes.isEmpty)
        XCTAssertTrue(WatchSyncCoordinator.acceptFlushResult(
            started: WatchAccount(clientId: "client-a", generation: 1, attemptId: "attempt-a"),
            current: WatchAccount(clientId: "client-a", generation: 1, attemptId: "")
        ))
    }

    func testWaitingFlushDoesNotSendTheNextAccountWithTheOldToken() async {
        let backend = TokenBackend()
        backend.delay = 50_000_000
        let sync = WatchSyncCoordinator()
        sync.bind(clientId: "client-a", generation: 1, attemptId: "attempt-a")
        sync.enqueueFinish(log("finish-a"))
        let tokenA = token(sub: "client-a")
        let tokenB = token(sub: "client-b")
        async let first = sync.flush(accessToken: tokenA, backend: backend, includeAttempt: true)
        try? await Task.sleep(nanoseconds: 10_000_000)
        async let waiting = sync.flush(accessToken: tokenA, backend: backend, includeAttempt: true)
        try? await Task.sleep(nanoseconds: 10_000_000)
        sync.bind(clientId: "client-b", generation: 2, attemptId: "")
        sync.enqueueFinish(log("finish-b"))
        _ = await (first, waiting)
        _ = await sync.flush(accessToken: tokenB, backend: backend, includeAttempt: true)
        XCTAssertEqual(backend.tokensForFinish["finish-b"], tokenB)
        XCTAssertNotEqual(backend.tokensForFinish["finish-b"], tokenA)
    }
}

private final class TokenBackend: WatchBackend, @unchecked Sendable {
    var delay: UInt64 = 0
    private let lock = NSLock()
    private(set) var tokensForFinish: [String: String] = [:]

    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws -> [String: Any]? {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        return nil
    }

    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        lock.lock()
        tokensForFinish[entry.id] = accessToken
        lock.unlock()
    }
}
