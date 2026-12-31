import Foundation

/// One row from the `exercises` library. Equipment lives on `equipmentIds`.
public struct LibraryExercise: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var equipment: [String]

    public init(id: String, name: String, equipment: [String]) {
        self.id = id
        self.name = name
        self.equipment = equipment
    }
}

/// Watch copy of the exercise library. Match by id, then by name.
/// Saved program rows in `client_records` do not carry equipment.
public struct ExerciseLibrary: Codable, Equatable, Sendable {
    public var exercises: [LibraryExercise]

    public init(exercises: [LibraryExercise] = []) {
        self.exercises = exercises
    }

    public var isEmpty: Bool { exercises.isEmpty }

    public static func parse(rows: [[String: Any]]) -> ExerciseLibrary {
        let parsed: [LibraryExercise] = rows.compactMap { row in
            let data = row["data"] as? [String: Any] ?? row
            let id = string(row["id"]) ?? string(data["id"]) ?? ""
            let name = string(data["name"]) ?? ""
            guard !id.isEmpty || !name.isEmpty else { return nil }
            return LibraryExercise(id: id, name: name, equipment: equipment(from: data))
        }
        return ExerciseLibrary(exercises: parsed)
    }

    public func match(exerciseId: String?, name: String) -> LibraryExercise? {
        let id = exerciseId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !id.isEmpty, let found = exercises.first(where: { $0.id == id }) {
            return found
        }
        let needle = Self.normalize(name)
        guard !needle.isEmpty else { return nil }
        return exercises.first { Self.normalize($0.name) == needle }
    }

    public func applying(to exercise: ExercisePrescription) -> ExercisePrescription {
        guard let found = match(exerciseId: exercise.exerciseId, name: exercise.name) else {
            return exercise
        }
        var next = exercise
        if !found.equipment.isEmpty {
            next.equipment = found.equipment
        }
        if (next.exerciseId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !found.id.isEmpty {
            next.exerciseId = found.id
        }
        return next
    }

    public func applying(to day: ProgramDay) -> ProgramDay {
        var next = day
        next.exercises = day.exercises.map(applying(to:))
        return next
    }

    public func applying(to program: SavedProgram) -> SavedProgram {
        var next = program
        next.programDays = program.programDays.map(applying(to:))
        return next
    }

    public func applying(to programs: [SavedProgram]) -> [SavedProgram] {
        programs.map(applying(to:))
    }

    public static func equipment(from data: [String: Any]) -> [String] {
        if let list = data["equipmentIds"] as? [String] { return list }
        if let list = data["equipment"] as? [String] { return list }
        return []
    }

    private static func string(_ raw: Any?) -> String? {
        if let value = raw as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
