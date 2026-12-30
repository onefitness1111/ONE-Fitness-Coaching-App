import Foundation

struct ClientPayload {
    var programs: [SavedProgram]
    var logs: [WorkoutLogEntry]
}

final class BackendClient {
    static let shared = BackendClient()

    /// Same publishable project the iPhone app uses. RLS still applies.
    /// The watch never stores a password.
    private let base = URL(string: "https://rivhgutksyddeckieknc.supabase.co")!
    private let publishableKey = "sb_publishable_csuTIe9FRmkrMdDeXNza5w_p_YDazdr"

    func loadClient(clientId: String, accessToken: String) async throws -> ClientPayload {
        var request = URLRequest(url: base.appendingPathComponent("rest/v1/client_records"))
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "profile_id", value: "eq.\(clientId)"),
            URLQueryItem(name: "select", value: "data"),
        ]
        request.url = components.url
        let (data, _) = try await URLSession.shared.data(for: request)
        let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        let record = rows.first?["data"] as? [String: Any] ?? [:]
        return ClientPayload(
            programs: parsePrograms(record["savedPrograms"]),
            logs: parseLogs(record["workoutLogs"])
        )
    }

    /// Same RPC the iPhone uses, so a watch-saved workout appears in phone history.
    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {
        var request = URLRequest(url: base.appendingPathComponent("rest/v1/rpc/append_workout_log"))
        request.httpMethod = "POST"
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "p_client": clientId,
            "p_entry": workoutLogJSON(entry),
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        _ = try await URLSession.shared.data(for: request)
    }

    func workoutLogJSON(_ entry: WorkoutLogEntry) -> [String: Any] {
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
        return json
    }

    func loadLiveSets(clientId: String, dayId: String, programId: String, date: String, accessToken: String) async throws -> [[String: Any]] {
        var request = URLRequest(url: base.appendingPathComponent("rest/v1/live_set_logs"))
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: "eq.\(clientId)"),
            URLQueryItem(name: "day_id", value: "eq.\(dayId)"),
            URLQueryItem(name: "program_id", value: "eq.\(programId)"),
            URLQueryItem(name: "log_date", value: "eq.\(date)"),
            URLQueryItem(name: "select", value: "exercise_name,set_num,reps,weight,reps_at,weight_at,ended_at"),
        ]
        request.url = components.url
        let (data, _) = try await URLSession.shared.data(for: request)
        return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
    }

    func flush(ops: [OutboxOp], accessToken: String) async throws {
        for op in ops {
            var request = URLRequest(url: base.appendingPathComponent("rest/v1/rpc/upsert_live_set"))
            request.httpMethod = "POST"
            request.setValue(publishableKey, forHTTPHeaderField: "apikey")
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = [
                "p_client": op.clientId,
                "p_date": op.date,
                "p_day": op.dayId,
                "p_program": op.programId,
                "p_exercise": op.exerciseId,
                "p_set": op.setNum,
                "p_field": op.field,
                "p_value": op.value ?? NSNull(),
                "p_at": ISO8601DateFormatter().string(from: op.at),
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            _ = try await URLSession.shared.data(for: request)
        }
    }

    private func parsePrograms(_ raw: Any?) -> [SavedProgram] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            let id = item["id"] as? String ?? ""
            let name = item["name"] as? String ?? "Program"
            let status = item["status"] as? String ?? "active"
            let days = (item["programDays"] as? [[String: Any]] ?? []).map(parseDay)
            guard !id.isEmpty else { return nil }
            return SavedProgram(id: id, name: name, status: status, programDays: days)
        }
    }

    private func parseDay(_ item: [String: Any]) -> ProgramDay {
        let exercises = (item["exercises"] as? [[String: Any]] ?? []).map { ex in
            ExercisePrescription(
                id: ex["id"] as? String ?? UUID().uuidString,
                name: ex["name"] as? String ?? "Exercise",
                exerciseId: ex["exerciseId"] as? String,
                sets: ex["sets"] as? Int ?? 3,
                reps: ex["reps"] as? Int ?? 0,
                weight: (ex["weight"] as? String) ?? (ex["weight"] as? NSNumber)?.stringValue,
                time: ex["time"] as? String,
                distance: ex["distance"] as? String,
                rest: (ex["rest"] as? String) ?? (ex["rest"] as? NSNumber)?.stringValue,
                laterality: ex["laterality"] as? String ?? "bilateral",
                supersetId: ex["supersetId"] as? String,
                rounds: ex["rounds"] as? Int,
                boxingDrill: ex["boxingDrill"] as? Bool ?? false,
                equipment: Self.equipment(from: ex)
            )
        }
        return ProgramDay(
            id: item["id"] as? String ?? UUID().uuidString,
            title: item["title"] as? String ?? "Day",
            exercises: exercises,
            suggested: (item["kind"] as? String) == "suggested"
        )
    }

    private func parseLogs(_ raw: Any?) -> [WorkoutLogEntry] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let exercises = (item["exercises"] as? [[String: Any]] ?? []).map { ex in
                let sets = (ex["sets"] as? [[String: Any]] ?? []).map { set in
                    LoggedSet(
                        setNum: set["setNum"] as? Int ?? 0,
                        targetReps: set["targetReps"] as? Int ?? 0,
                        completedReps: set["completedReps"] as? Int,
                        completedWeight: (set["completedWeight"] as? NSNumber)?.doubleValue,
                        completedTime: set["completedTime"] as? String,
                        completedDistance: set["completedDistance"] as? String,
                        completed: set["completed"] as? Bool ?? false
                    )
                }
                return LoggedExercise(
                    name: ex["name"] as? String ?? "",
                    exerciseId: ex["exerciseId"] as? String,
                    sets: sets,
                    roundsPlanned: ex["roundsPlanned"] as? Int,
                    roundsCompleted: ex["roundsCompleted"] as? Int
                )
            }
            return WorkoutLogEntry(
                id: id,
                date: item["date"] as? String ?? "",
                programId: item["programId"] as? String ?? "",
                programName: item["programName"] as? String ?? "",
                dayId: item["dayId"] as? String ?? "",
                dayTitle: item["dayTitle"] as? String ?? "",
                exercises: exercises,
                loggedAt: item["loggedAt"] as? String,
                loggedBy: item["loggedBy"] as? String ?? "client",
                durationMin: item["durationMin"] as? Int
            )
        }
    }

    private static func equipment(from exercise: [String: Any]) -> [String] {
        if let list = exercise["equipment"] as? [String] { return list }
        if let list = exercise["equipmentIds"] as? [String] { return list }
        let details = exercise["details"] as? [String: Any]
        let library = details?["library"] as? [String: Any]
        if let list = library?["equipment"] as? [String] { return list }
        return []
    }
}
