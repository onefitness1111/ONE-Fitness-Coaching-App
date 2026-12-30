import Foundation

/// Exact watch HTTP contract. BackendClient sends these requests unchanged.
public enum WatchSyncRequests {
    public static let legacyLiveColumns = "exercise_name,set_num,reps,weight,reps_at,weight_at,ended_at,attempt_id"
    public static let watchLiveColumns = "exercise_name,set_num,reps,weight,reps_at,weight_at,ended_at,attempt_id,time_text,time_at,distance_text,distance_at,revision,reps_cleared,weight_cleared,time_cleared,distance_cleared"

    public static func capabilityPath() -> String { "rest/v1/rpc/watch_sync_capability" }
    public static func ownSetPath() -> String { "rest/v1/rpc/watch_upsert_own_set" }
    public static func ownLogPath() -> String { "rest/v1/rpc/watch_append_own_log" }

    public static func legacyLiveQuery(clientId: String, dayId: String, programId: String, date: String) -> [URLQueryItem] {
        [
            URLQueryItem(name: "client_id", value: "eq.\(clientId)"),
            URLQueryItem(name: "day_id", value: "eq.\(dayId)"),
            URLQueryItem(name: "program_id", value: "eq.\(programId)"),
            URLQueryItem(name: "log_date", value: "eq.\(date)"),
            URLQueryItem(name: "select", value: legacyLiveColumns),
        ]
    }

    public static func watchLiveQuery(clientId: String, dayId: String, date: String) -> [URLQueryItem] {
        [
            URLQueryItem(name: "client_id", value: "eq.\(clientId)"),
            URLQueryItem(name: "day_id", value: "eq.\(dayId)"),
            URLQueryItem(name: "log_date", value: "eq.\(date)"),
            URLQueryItem(name: "select", value: watchLiveColumns),
        ]
    }

    public static func ownSetBody(_ op: OutboxOp) -> [String: Any] {
        [
            "p_date": op.date,
            "p_day": op.dayId,
            "p_program": op.programId,
            "p_exercise": op.exerciseId,
            "p_set": op.setNum,
            "p_field": op.field,
            "p_value": op.value ?? NSNull(),
            "p_at": WatchTimestamp.string(from: op.at),
            "p_attempt": op.attemptId,
            "p_text": op.text ?? NSNull(),
            "p_cleared": op.value == nil && (op.text == nil || op.text?.isEmpty == true),
        ]
    }

    public static func ownLogBody(_ entry: WorkoutLogEntry) -> [String: Any] {
        var json = ProgramParser.workoutLogJSON(entry)
        json["watchShared"] = true
        return ["p_entry": json]
    }

    /// Only a missing function is a definitive "migration is not applied".
    public static func capabilityMissing(status: Int, body: String) -> Bool {
        HTTPOutcome.classify(status: status, body: body) == .missingFunction
    }
}
