import Foundation

/// Read-only program seed for screenshot runs. Never written back to a server.
public struct FixtureSeed: Sendable {
    public var firstName: String
    public var clientId: String
    public var programs: [SavedProgram]
    public var history: [WorkoutLogEntry]
    public var nextDayId: String?

    public init(
        firstName: String,
        clientId: String,
        programs: [SavedProgram],
        history: [WorkoutLogEntry],
        nextDayId: String? = nil
    ) {
        self.firstName = firstName
        self.clientId = clientId
        self.programs = programs
        self.history = history
        self.nextDayId = nextDayId
    }

    public var activeProgram: SavedProgram? {
        programs.first { $0.status == "active" } ?? programs.first
    }

    public func nextDay() -> ProgramDay? {
        guard let program = activeProgram else { return nil }
        if let nextDayId, let match = program.programDays.first(where: { $0.id == nextDayId }) {
            return match
        }
        let done = Set(history.filter { $0.programId == program.id }.map(\.dayId))
        return program.programDays.first { !$0.suggested && !done.contains($0.id) }
            ?? program.programDays.first { !$0.suggested }
            ?? program.programDays.first
    }

    public static func parse(_ data: Data) throws -> FixtureSeed {
        let raw = try JSONSerialization.jsonObject(with: data)
        guard let root = raw as? [String: Any] else {
            throw FixtureSeedError.invalid
        }
        let record = (root["data"] as? [String: Any]) ?? root
        let client = (root["client"] as? [String: Any]) ?? (record["client"] as? [String: Any]) ?? [:]
        let first = firstName(from: client) ?? firstName(from: root) ?? firstName(from: record) ?? "Client"
        let clientId = string(root["clientId"]) ?? string(root["profileId"]) ?? string(record["id"]) ?? "test-account"
        var programs = parsePrograms(record["savedPrograms"] ?? root["savedPrograms"] ?? root["programs"])
        if programs.isEmpty, let program = (root["program"] as? [String: Any]) ?? (record["program"] as? [String: Any]) {
            programs = parsePrograms([program])
        }
        let history = parseLogs(record["workoutLogs"] ?? root["workoutLogs"] ?? root["history"])
        let next = (root["nextWorkout"] as? [String: Any]) ?? (record["nextWorkout"] as? [String: Any]) ?? [:]
        let nextDayId = string(root["nextDayId"]) ?? string(record["nextDayId"]) ?? string(next["dayId"])
        return FixtureSeed(
            firstName: first,
            clientId: clientId,
            programs: programs,
            history: history,
            nextDayId: nextDayId
        )
    }

    private static func firstName(from dict: [String: Any]) -> String? {
        if let name = string(dict["firstName"]) { return name }
        if let name = string(dict["first_name"]) { return name }
        if let full = string(dict["name"]) ?? string(dict["clientName"]) {
            return full.split(separator: " ").first.map(String.init)
        }
        return nil
    }

    private static func parsePrograms(_ raw: Any?) -> [SavedProgram] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            let id = string(item["id"]) ?? ""
            guard !id.isEmpty else { return nil }
            let days = (item["programDays"] as? [[String: Any]] ?? []).map(parseDay)
            return SavedProgram(
                id: id,
                name: string(item["nameRedacted"]) ?? string(item["name"]) ?? "Program",
                status: string(item["status"]) ?? "active",
                programDays: days
            )
        }
    }

    private static func parseDay(_ item: [String: Any]) -> ProgramDay {
        let exercises = (item["exercises"] as? [[String: Any]] ?? []).map { ex in
            ExercisePrescription(
                id: string(ex["id"]) ?? UUID().uuidString,
                name: string(ex["name"]) ?? "Exercise",
                exerciseId: string(ex["exerciseId"]),
                sets: int(ex["sets"]) ?? 3,
                reps: int(ex["reps"]) ?? 0,
                weight: string(ex["weight"]),
                time: string(ex["time"]),
                distance: string(ex["distance"]),
                rest: string(ex["rest"]),
                laterality: string(ex["laterality"]) ?? "bilateral",
                supersetId: string(ex["supersetId"]),
                rounds: int(ex["rounds"]),
                boxingDrill: (ex["boxingDrill"] as? Bool) ?? false,
                equipment: equipment(from: ex),
                swappedIn: (ex["swappedIn"] as? Bool) ?? false
            )
        }
        return ProgramDay(
            id: string(item["id"]) ?? UUID().uuidString,
            title: string(item["title"]) ?? "Day",
            exercises: exercises,
            suggested: string(item["kind"]) == "suggested" || (item["suggested"] as? Bool) == true,
            boxing: BoxingDayClock.parse(item["boxing"])
        )
    }

    private static func parseLogs(_ raw: Any?) -> [WorkoutLogEntry] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let id = string(item["id"]) else { return nil }
            let exercises = (item["exercises"] as? [[String: Any]] ?? []).map { ex in
                let sets = (ex["sets"] as? [[String: Any]] ?? []).map { set in
                    LoggedSet(
                        setNum: int(set["setNum"]) ?? 0,
                        targetReps: int(set["targetReps"]) ?? 0,
                        completedReps: int(set["completedReps"]),
                        completedWeight: double(set["completedWeight"]),
                        completedTime: string(set["completedTime"]),
                        completedDistance: string(set["completedDistance"]),
                        completed: (set["completed"] as? Bool) ?? false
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
                durationMin: int(item["durationMin"])
            )
        }
    }

    private static func equipment(from exercise: [String: Any]) -> [String] {
        if let list = exercise["equipment"] as? [String] { return list }
        let details = exercise["details"] as? [String: Any]
        let library = details?["library"] as? [String: Any]
        if let list = library?["equipment"] as? [String] { return list }
        return []
    }

    private static func string(_ raw: Any?) -> String? {
        if let value = raw as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let value = raw as? NSNumber { return value.stringValue }
        return nil
    }

    private static func int(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let value = raw as? String { return Int(value) }
        return nil
    }

    private static func double(_ raw: Any?) -> Double? {
        if let value = raw as? Double { return value }
        if let value = raw as? NSNumber { return value.doubleValue }
        if let value = raw as? String { return Double(value) }
        return nil
    }
}

public enum FixtureSeedError: Error {
    case invalid
}
