import Foundation

/// Exact watch HTTP contract. BackendClient sends these requests unchanged.
public enum WatchSyncRequests {
    public static let legacyLiveColumns = "exercise_name,set_num,reps,weight,reps_at,weight_at,ended_at,attempt_id"
    public static let watchLiveColumns = "exercise_name,set_num,reps,weight,reps_at,weight_at,ended_at,attempt_id,time_text,time_at,distance_text,distance_at,revision,reps_cleared,weight_cleared,time_cleared,distance_cleared,first_side_reps,first_side_reps_at,first_side_reps_cleared,other_side_reps,other_side_reps_at,other_side_reps_cleared,first_side_weight,first_side_weight_at,first_side_weight_cleared,other_side_weight,other_side_weight_at,other_side_weight_cleared,first_side_time,first_side_time_at,first_side_time_cleared,other_side_time,other_side_time_at,other_side_time_cleared,completed,completed_at"

    public static func capabilityPath() -> String { "rest/v1/rpc/watch_sync_capability" }
    public static func ownSetPath() -> String { "rest/v1/rpc/watch_upsert_own_set" }
    public static func ownLogPath() -> String { "rest/v1/rpc/watch_append_own_log" }
    public static func startAttemptPath() -> String { "rest/v1/rpc/watch_start_attempt" }
    public static func openAttemptPath() -> String { "rest/v1/rpc/watch_open_attempt" }
    public static func endAttemptPath() -> String { "rest/v1/rpc/watch_end_attempt" }

    public static func legacyLiveQuery(clientId: String, dayId: String, programId: String, date: String) -> [URLQueryItem] {
        [
            URLQueryItem(name: "client_id", value: "eq.\(clientId)"),
            URLQueryItem(name: "day_id", value: "eq.\(dayId)"),
            URLQueryItem(name: "program_id", value: "eq.\(programId)"),
            URLQueryItem(name: "log_date", value: "eq.\(date)"),
            URLQueryItem(name: "select", value: legacyLiveColumns),
        ]
    }

    public static func watchLiveQuery(clientId: String, dayId: String, date: String, attemptId: String) -> [URLQueryItem] {
        [
            URLQueryItem(name: "attempt_id", value: "eq.\(attemptId)"),
            URLQueryItem(name: "select", value: watchLiveColumns),
        ]
    }

    public static func startAttemptBody(clientId: String, date: String, dayId: String, programId: String, attemptId: String, startedAt: String) -> [String: Any] {
        [
            "p_client": clientId,
            "p_date": date,
            "p_day": dayId,
            "p_program": programId,
            "p_attempt_id": attemptId,
            "p_started_at": startedAt,
        ]
    }

    public static func canonicalAttemptId(_ response: [String: Any]?) -> String {
        if let id = response?["attempt_id"] as? String, !id.isEmpty { return id }
        if let row = response?["row"] as? [String: Any], let id = row["attempt_id"] as? String { return id }
        return ""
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
