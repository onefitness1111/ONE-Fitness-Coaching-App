import XCTest
@testable import ONEFitnessWorkoutKit

final class ContractTests: XCTestCase {
    func testWatchRequestsUseOnlyLiveColumnsAndWatchRPCs() {
        XCTAssertFalse(WatchSyncRequests.legacyLiveColumns.contains("time_text"))
        XCTAssertFalse(WatchSyncRequests.legacyLiveColumns.contains("revision"))
        XCTAssertTrue(WatchSyncRequests.watchLiveColumns.contains("time_cleared"))
        XCTAssertTrue(WatchSyncRequests.watchLiveColumns.contains("distance_cleared"))
        XCTAssertEqual(WatchSyncRequests.ownSetPath(), "rest/v1/rpc/watch_upsert_own_set")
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
}
