import Foundation

public struct LiveSetRow: Equatable, Sendable {
    public var exerciseName: String
    public var setNum: Int
    public var reps: Double?
    public var weight: Double?
    public var repsAt: Date?
    public var weightAt: Date?
    public var timeText: String?
    public var timeAt: Date?
    public var distanceText: String?
    public var distanceAt: Date?
    public var endedAt: Date?
    public var attemptId: String?
    public var revision: Int?
    public var repsCleared: Bool
    public var weightCleared: Bool
    public var timeCleared: Bool
    public var distanceCleared: Bool
    public var applied: Bool?

    public init(
        exerciseName: String,
        setNum: Int,
        reps: Double? = nil,
        weight: Double? = nil,
        repsAt: Date? = nil,
        weightAt: Date? = nil,
        timeText: String? = nil,
        timeAt: Date? = nil,
        distanceText: String? = nil,
        distanceAt: Date? = nil,
        endedAt: Date? = nil,
        attemptId: String? = nil,
        revision: Int? = nil,
        repsCleared: Bool = false,
        weightCleared: Bool = false,
        timeCleared: Bool = false,
        distanceCleared: Bool = false,
        applied: Bool? = nil
    ) {
        self.exerciseName = exerciseName
        self.setNum = setNum
        self.reps = reps
        self.weight = weight
        self.repsAt = repsAt
        self.weightAt = weightAt
        self.timeText = timeText
        self.timeAt = timeAt
        self.distanceText = distanceText
        self.distanceAt = distanceAt
        self.endedAt = endedAt
        self.attemptId = attemptId
        self.revision = revision
        self.repsCleared = repsCleared
        self.weightCleared = weightCleared
        self.timeCleared = timeCleared
        self.distanceCleared = distanceCleared
        self.applied = applied
    }

    public static func parse(_ row: [String: Any]) -> LiveSetRow? {
        let setNum = ProgramParser.int(row["set_num"]) ?? 0
        guard setNum > 0 else { return nil }
        return LiveSetRow(
            exerciseName: ProgramParser.string(row["exercise_name"]) ?? "",
            setNum: setNum,
            reps: ProgramParser.double(row["reps"]),
            weight: ProgramParser.double(row["weight"]),
            repsAt: WatchTimestamp.date(from: row["reps_at"]),
            weightAt: WatchTimestamp.date(from: row["weight_at"]),
            timeText: ProgramParser.string(row["time_text"]),
            timeAt: WatchTimestamp.date(from: row["time_at"]),
            distanceText: ProgramParser.string(row["distance_text"]),
            distanceAt: WatchTimestamp.date(from: row["distance_at"]),
            endedAt: WatchTimestamp.date(from: row["ended_at"]),
            attemptId: ProgramParser.string(row["attempt_id"]),
            revision: ProgramParser.int(row["revision"]),
            repsCleared: (row["reps_cleared"] as? Bool) ?? false,
            weightCleared: (row["weight_cleared"] as? Bool) ?? false,
            timeCleared: (row["time_cleared"] as? Bool) ?? false,
            distanceCleared: (row["distance_cleared"] as? Bool) ?? false,
            applied: row["applied"] as? Bool
        )
    }
}

public enum LiveReconcile {
    /// A legacy ended row with no attempt id must not finish a new attempt.
    public static func shouldApplyRemoteFinish(row: LiveSetRow, currentAttemptId: String?) -> Bool {
        guard row.endedAt != nil, let currentAttemptId, !currentAttemptId.isEmpty else { return false }
        guard let rowAttempt = row.attemptId, !rowAttempt.isEmpty else { return false }
        return rowAttempt == currentAttemptId
    }

    public static func belongsToAttempt(_ row: LiveSetRow, attemptId: String?, migrationApplied: Bool) -> Bool {
        guard let attemptId, !attemptId.isEmpty else { return row.attemptId == nil || row.attemptId?.isEmpty == true }
        if migrationApplied {
            // A coach set logged before the watch attempt opened has no attempt id.
            return row.attemptId == attemptId || row.attemptId == nil || row.attemptId?.isEmpty == true
        }
        // Before the migration every row is shared by client/date/day/set.
        return row.attemptId == nil || row.attemptId == attemptId
    }

    public static func apply(row: LiveSetRow, to engine: SessionEngine, exerciseId: String) {
        if let at = row.repsAt {
            engine.applyRemote(exerciseId: exerciseId, setNum: row.setNum, field: "reps", value: row.repsCleared ? nil : row.reps, at: at)
        }
        if let at = row.weightAt {
            engine.applyRemote(exerciseId: exerciseId, setNum: row.setNum, field: "weight", value: row.weightCleared ? nil : row.weight, at: at)
        }
        if let at = row.timeAt {
            engine.applyRemoteText(exerciseId: exerciseId, setNum: row.setNum, field: "time", text: row.timeCleared ? nil : row.timeText, at: at)
        }
        if let at = row.distanceAt {
            engine.applyRemoteText(exerciseId: exerciseId, setNum: row.setNum, field: "distance", text: row.distanceCleared ? nil : row.distanceText, at: at)
        }
    }
}
