import Foundation

/// Same per-field merge as SQL `merge_workout_set` and Dart `mergeWatchLogs`.
public enum WatchLogMerge {
    public static func mergeSet(older: [String: Any]?, newer: [String: Any]?) -> [String: Any]? {
        guard let older else { return newer }
        guard let newer else { return older }
        if isBlank(newer), stamp(newer["setLoggedAt"]) == nil, clearedFields(newer).isEmpty {
            return older
        }
        var merged = older
        let fields = [
            "completedReps", "completedWeight", "completedTime", "completedDistance",
            "firstSideReps", "otherSideReps", "firstSideWeight", "otherSideWeight",
            "firstSideTime", "otherSideTime",
        ]
        for field in fields {
            merged = mergeField(field: field, older: older, newer: newer, merged: merged)
        }
        if let newSetAt = stamp(newer["setLoggedAt"]),
           stamp(older["setLoggedAt"]) == nil || newSetAt >= stamp(older["setLoggedAt"])! {
            merged["setLoggedAt"] = newer["setLoggedAt"]
        }
        return merged
    }

    public static func loggedSet(from raw: [String: Any]) -> LoggedSet {
        LoggedSet(
            setNum: int(raw["setNum"]) ?? 0,
            targetReps: int(raw["targetReps"]) ?? 0,
            completedReps: int(raw["completedReps"]),
            completedWeight: double(raw["completedWeight"]),
            completedTime: string(raw["completedTime"]),
            completedDistance: string(raw["completedDistance"]),
            completed: (raw["completed"] as? Bool) ?? false,
            firstSideReps: int(raw["firstSideReps"]),
            otherSideReps: int(raw["otherSideReps"]),
            firstSideWeight: double(raw["firstSideWeight"]),
            otherSideWeight: double(raw["otherSideWeight"]),
            firstSideTime: string(raw["firstSideTime"]),
            otherSideTime: string(raw["otherSideTime"]),
            setLoggedAt: string(raw["setLoggedAt"]),
            repsAt: string(raw["repsAt"]),
            weightAt: string(raw["weightAt"]),
            timeAt: string(raw["timeAt"]),
            distanceAt: string(raw["distanceAt"]),
            clearedFields: clearedFields(raw)
        )
    }

    private static func mergeField(field: String, older: [String: Any], newer: [String: Any], merged: [String: Any]) -> [String: Any] {
        var next = merged
        let stampKey = stampKey(for: field)
        let oldAt = stamp(older[stampKey]) ?? stamp(older["setLoggedAt"])
        let newAt = stamp(newer[stampKey]) ?? stamp(newer["setLoggedAt"])
        if clearedFields(newer).contains(field) {
            if oldAt == nil || newAt == nil || newAt! >= oldAt! {
                next[field] = NSNull()
                next[stampKey] = newer[stampKey] ?? newer["setLoggedAt"]
                var cleared = Set(clearedFields(next))
                cleared.insert(field)
                next["clearedFields"] = Array(cleared).sorted()
            }
            return next
        }
        if isAbsent(newer[field]) {
            return next
        }
        if clearedFields(older).contains(field), newAt == nil || oldAt == nil || newAt! <= oldAt! {
            return next
        }
        if isAbsent(older[field]) || oldAt == nil || newAt == nil || newAt! >= oldAt! {
            next[field] = newer[field]
            if newer[stampKey] != nil { next[stampKey] = newer[stampKey] }
            var cleared = clearedFields(next).filter { $0 != field }
            next["clearedFields"] = cleared
        }
        return next
    }

    private static func stampKey(for field: String) -> String {
        switch field {
        case "completedReps": return "repsAt"
        case "completedWeight": return "weightAt"
        case "completedTime": return "timeAt"
        case "completedDistance": return "distanceAt"
        default: return field + "At"
        }
    }

    private static func stamp(_ raw: Any?) -> Date? {
        WatchTimestamp.date(from: raw)
    }

    private static func clearedFields(_ raw: [String: Any]) -> [String] {
        (raw["clearedFields"] as? [String]) ?? []
    }

    private static func isAbsent(_ raw: Any?) -> Bool {
        raw == nil || raw is NSNull || (raw as? String)?.isEmpty == true
    }

    private static func isBlank(_ raw: [String: Any]) -> Bool {
        let completed = (raw["completed"] as? Bool) ?? false
        return !completed
            && isAbsent(raw["completedReps"])
            && isAbsent(raw["completedWeight"])
            && isAbsent(raw["completedTime"])
            && isAbsent(raw["completedDistance"])
            && isAbsent(raw["firstSideReps"])
            && isAbsent(raw["otherSideReps"])
    }

    private static func int(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? Double { return Int(value) }
        if let value = raw as? NSNumber { return value.intValue }
        return nil
    }

    private static func double(_ raw: Any?) -> Double? {
        if let value = raw as? Double { return value }
        if let value = raw as? Int { return Double(value) }
        if let value = raw as? NSNumber { return value.doubleValue }
        return nil
    }

    private static func string(_ raw: Any?) -> String? {
        raw as? String
    }
}
