import XCTest
@testable import ONEFitnessWorkoutKit

final class ContractTests: XCTestCase {
    func testWatchRequestsUseOnlyLiveColumnsAndWatchRPCs() {
        XCTAssertFalse(WatchSyncRequests.legacyLiveColumns.contains("time_text"))
        XCTAssertFalse(WatchSyncRequests.legacyLiveColumns.contains("revision"))
        XCTAssertTrue(WatchSyncRequests.watchLiveColumns.contains("time_cleared"))
        XCTAssertTrue(WatchSyncRequests.watchLiveColumns.contains("distance_cleared"))
        XCTAssertEqual(WatchSyncRequests.ownSetPath(), "rest/v1/rpc/watch_upsert_own_set")
        XCTAssertTrue(WatchSyncRequests.watchLiveColumns.contains("first_side_time"))
        let query = WatchSyncRequests.watchLiveQuery(clientId: "c", dayId: "push", date: "2026-12-30", attemptId: "attempt-a")
        XCTAssertEqual(query.first?.name, "attempt_id")
        XCTAssertEqual(WatchSyncRequests.startAttemptPath(), "rest/v1/rpc/watch_start_attempt")
        XCTAssertEqual(WatchSyncRequests.ownLogPath(), "rest/v1/rpc/watch_append_own_log")
        XCTAssertTrue(WatchSyncRequests.capabilityMissing(status: 404, body: "PGRST202"))
        XCTAssertFalse(WatchSyncRequests.capabilityMissing(status: 400, body: "column live_set_logs.time_text does not exist"))
        XCTAssertFalse(WatchSyncRequests.capabilityMissing(status: 500, body: "upstream"))
    }

    func testFinishJSONEmitsPerFieldStampsAndClears() {
        var set = LoggedSet(setNum: 1, completedReps: 8, completed: true, setLoggedAt: "2026-12-30T12:00:00Z")
        set.repsAt = "2026-12-30T12:00:00Z"
        set.clearedFields = ["completedWeight"]
        let entry = WorkoutLogEntry(
            id: "attempt-a",
            date: "2026-12-30",
            programId: "prog",
            programName: "P",
            dayId: "push",
            dayTitle: "Push",
            exercises: [LoggedExercise(name: "Bench", sets: [set])]
        )
        let json = ProgramParser.workoutLogJSON(entry)
        let exercises = json["exercises"] as? [[String: Any]]
        let item = (exercises?.first?["sets"] as? [[String: Any]])?.first
        XCTAssertEqual(item?["repsAt"] as? String, "2026-12-30T12:00:00Z")
        XCTAssertEqual(item?["clearedFields"] as? [String], ["completedWeight"])
        XCTAssertTrue(item?["completedWeight"] is NSNull)
    }

    func testWritesContractFixtureFromTheRealWatchBuilder() throws {
        let op = OutboxOp(
            clientId: "10000000-0000-0000-0000-000000000004",
            date: String(ISO8601DateFormatter().string(from: Date()).prefix(10)),
            dayId: "day-contract-swift",
            programId: "prog-1",
            exerciseId: "Bench Press",
            setNum: 1,
            field: "weight",
            value: 145,
            at: Date(),
            attemptId: "att-contract-swift"
        )
        let body = WatchSyncRequests.ownSetBody(op)
        let start = WatchSyncRequests.startAttemptBody(
            clientId: op.clientId,
            date: op.date,
            dayId: op.dayId,
            programId: op.programId,
            attemptId: op.attemptId,
            startedAt: ISO8601DateFormatter().string(from: Date())
        )
        let payload: [String: Any] = [
            "own_set": ["path": "/rpc/watch_upsert_own_set", "body": body],
            "start": ["path": "/rpc/watch_start_attempt", "body": start],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("supabase/unapplied/watch-sync/contract_swift.json")
        try data.write(to: url)
        XCTAssertEqual(body["p_attempt"] as? String, "att-contract-swift")
    }
}
