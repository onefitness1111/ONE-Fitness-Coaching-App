import Foundation

/// Parses the same `client_records.data` shape the iPhone reads.
public enum ProgramParser {
    public static func programs(from raw: Any?) -> [SavedProgram] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap(program)
    }

    public static func program(_ item: [String: Any]) -> SavedProgram? {
        let id = string(item["id"]) ?? ""
        guard !id.isEmpty else { return nil }
        let days = (item["programDays"] as? [[String: Any]] ?? []).map(day)
        return SavedProgram(
            id: id,
            name: string(item["name"]) ?? "Program",
            status: string(item["status"]) ?? "active",
            programDays: days
        )
    }

    public static func day(_ item: [String: Any]) -> ProgramDay {
        let exercises = (item["exercises"] as? [[String: Any]] ?? []).map(exercise)
        return ProgramDay(
            id: string(item["id"]) ?? UUID().uuidString,
            title: string(item["title"]) ?? "Day",
            exercises: exercises,
            suggested: string(item["kind"]) == "suggested" || (item["suggested"] as? Bool) == true,
            boxing: BoxingDayClock.parse(item["boxing"]),
            startHere: (item["startHere"] as? Bool) == true,
            countsTowardFive: (item["countsTowardFive"] as? Bool) ?? true
        )
    }

    public static func exercise(_ ex: [String: Any]) -> ExercisePrescription {
        ExercisePrescription(
            id: string(ex["id"]) ?? UUID().uuidString,
            name: string(ex["name"]) ?? "Exercise",
            exerciseId: string(ex["exerciseId"]),
            sets: int(ex["sets"]) ?? 3,
            reps: int(ex["reps"]) ?? 0,
            weight: string(ex["weight"]) ?? numberString(ex["weight"]),
            time: string(ex["time"]) ?? numberString(ex["time"]),
            distance: string(ex["distance"]) ?? numberString(ex["distance"]),
            rest: string(ex["rest"]) ?? numberString(ex["rest"]),
            laterality: string(ex["laterality"]) ?? "bilateral",
            supersetId: string(ex["supersetId"]),
            rounds: int(ex["rounds"]),
            boxingDrill: (ex["boxingDrill"] as? Bool) ?? false,
            equipment: equipment(from: ex),
            swappedIn: (ex["swappedIn"] as? Bool) ?? false
        )
    }

    public static func logs(from raw: Any?) -> [WorkoutLogEntry] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap(log)
    }

    public static func log(_ item: [String: Any]) -> WorkoutLogEntry? {
        guard let id = string(item["id"]) else { return nil }
        let exercises = (item["exercises"] as? [[String: Any]] ?? []).map { ex -> LoggedExercise in
            let sets = (ex["sets"] as? [[String: Any]] ?? []).map { set in
                LoggedSet(
                    setNum: int(set["setNum"]) ?? 0,
                    targetReps: int(set["targetReps"]) ?? 0,
                    completedReps: int(set["completedReps"]),
                    completedWeight: double(set["completedWeight"]),
                    completedTime: string(set["completedTime"]),
                    completedDistance: string(set["completedDistance"]),
                    completed: (set["completed"] as? Bool) ?? false,
                    firstSideReps: int(set["firstSideReps"]),
                    otherSideReps: int(set["otherSideReps"]),
                    firstSideWeight: double(set["firstSideWeight"]),
                    otherSideWeight: double(set["otherSideWeight"]),
                    firstSideTime: string(set["firstSideTime"]),
                    otherSideTime: string(set["otherSideTime"]),
                    setLoggedAt: string(set["setLoggedAt"]),
                    repsAt: string(set["repsAt"]),
                    weightAt: string(set["weightAt"]),
                    timeAt: string(set["timeAt"]),
                    distanceAt: string(set["distanceAt"]),
                    clearedFields: (set["clearedFields"] as? [String]) ?? []
                )
            }
            return LoggedExercise(
                name: string(ex["name"]) ?? "",
                exerciseId: string(ex["exerciseId"]),
                sets: sets,
                roundsPlanned: int(ex["roundsPlanned"]),
                roundsCompleted: int(ex["roundsCompleted"])
            )
        }
        return WorkoutLogEntry(
            id: id,
            date: string(item["date"]) ?? "",
            programId: string(item["programId"]) ?? "",
            programName: string(item["programName"]) ?? "",
            dayId: string(item["dayId"]) ?? "",
            dayTitle: string(item["dayTitle"]) ?? "",
            exercises: exercises,
            loggedAt: string(item["loggedAt"]),
            loggedBy: string(item["loggedBy"]) ?? "client",
            durationMin: int(item["durationMin"]),
            incomplete: (item["incomplete"] as? Bool) ?? false
        )
    }

    public static func workoutLogJSON(_ entry: WorkoutLogEntry) -> [String: Any] {
        var json: [String: Any] = [
            "id": entry.id,
            "date": entry.date,
            "programId": entry.programId,
            "programName": entry.programName,
            "dayId": entry.dayId,
            "dayTitle": entry.dayTitle,
            "loggedBy": entry.loggedBy,
            "exercises": entry.exercises.map { exercise -> [String: Any] in
                var row: [String: Any] = [
                    "name": exercise.name,
                    "sets": exercise.sets.map { set -> [String: Any] in
                        var item: [String: Any] = [
                            "setNum": set.setNum,
                            "targetReps": set.targetReps,
                            "completed": set.completed,
                        ]
                        if let reps = set.completedReps { item["completedReps"] = reps }
                        if let weight = set.completedWeight { item["completedWeight"] = weight }
                        if let time = set.completedTime { item["completedTime"] = time }
                        if let distance = set.completedDistance { item["completedDistance"] = distance }
                        if let first = set.firstSideReps { item["firstSideReps"] = first }
                        if let other = set.otherSideReps { item["otherSideReps"] = other }
                        if let firstWeight = set.firstSideWeight { item["firstSideWeight"] = firstWeight }
                        if let otherWeight = set.otherSideWeight { item["otherSideWeight"] = otherWeight }
                        if let firstTime = set.firstSideTime { item["firstSideTime"] = firstTime }
                        if let otherTime = set.otherSideTime { item["otherSideTime"] = otherTime }
                        if let stamped = set.setLoggedAt { item["setLoggedAt"] = stamped }
                        if let stamped = set.repsAt { item["repsAt"] = stamped }
                        if let stamped = set.weightAt { item["weightAt"] = stamped }
                        if let stamped = set.timeAt { item["timeAt"] = stamped }
                        if let stamped = set.distanceAt { item["distanceAt"] = stamped }
                        if !set.clearedFields.isEmpty {
                            item["clearedFields"] = set.clearedFields
                            for field in set.clearedFields { item[field] = NSNull() }
                        }
                        return item
                    },
                ]
                if let exerciseId = exercise.exerciseId { row["exerciseId"] = exerciseId }
                if let planned = exercise.roundsPlanned { row["roundsPlanned"] = planned }
                if let done = exercise.roundsCompleted { row["roundsCompleted"] = done }
                return row
            },
        ]
        if let loggedAt = entry.loggedAt { json["loggedAt"] = loggedAt }
        if let duration = entry.durationMin { json["durationMin"] = duration }
        if entry.incomplete { json["incomplete"] = true }
        json["watchShared"] = true
        return json
    }

    public static func equipment(from exercise: [String: Any]) -> [String] {
        if let list = exercise["equipment"] as? [String] { return list }
        if let list = exercise["equipmentIds"] as? [String] { return list }
        let details = exercise["details"] as? [String: Any]
        let library = details?["library"] as? [String: Any]
        if let list = library?["equipment"] as? [String] { return list }
        return []
    }

    public static func string(_ raw: Any?) -> String? {
        if let value = raw as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let value = raw as? NSNumber { return value.stringValue }
        return nil
    }

    public static func int(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let value = raw as? String { return Int(value) }
        return nil
    }

    public static func double(_ raw: Any?) -> Double? {
        if let value = raw as? Double { return value }
        if let value = raw as? NSNumber { return value.doubleValue }
        if let value = raw as? String { return Double(value) }
        return nil
    }

    private static func numberString(_ raw: Any?) -> String? {
        if let value = raw as? NSNumber { return value.stringValue }
        return nil
    }
}
