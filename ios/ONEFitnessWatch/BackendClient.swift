import Foundation

struct ClientPayload {
    var programs: [SavedProgram]
    var logs: [WorkoutLogEntry]
}

final class BackendClient: WatchBackend, @unchecked Sendable {
    static let shared = BackendClient()

    /// Same publishable project the iPhone app uses. RLS still applies.
    /// The watch never stores a password.
    private let base = URL(string: "https://rivhgutksyddeckieknc.supabase.co")!
    private let publishableKey = "sb_publishable_csuTIe9FRmkrMdDeXNza5w_p_YDazdr"
    private(set) var migrationApplied = false
    private var capabilityChecked = false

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
        let data = try await send(request)
        let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        let record = rows.first?["data"] as? [String: Any] ?? [:]
        return ClientPayload(
            programs: ProgramParser.programs(from: record["savedPrograms"]),
            logs: ProgramParser.logs(from: record["workoutLogs"])
        )
    }

    func verifiedUserId(accessToken: String) async throws -> String {
        var request = URLRequest(url: base.appendingPathComponent("auth/v1/user"))
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let data = try await send(request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["id"] as? String) ?? ""
    }

    func refreshCapability(accessToken: String) async {
        if capabilityChecked { return }
        var request = URLRequest(url: base.appendingPathComponent("rest/v1/rpc/watch_sync_capability"))
        request.httpMethod = "POST"
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        do {
            _ = try await send(request)
            migrationApplied = true
            capabilityChecked = true
        } catch let failure as BackendFailure where failure.outcome == .missingFunction {
            migrationApplied = false
            capabilityChecked = true
        } catch {
            capabilityChecked = false
        }
    }

    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {
        await refreshCapability(accessToken: accessToken)
        let path = migrationApplied ? "rest/v1/rpc/watch_append_own_log" : "rest/v1/rpc/append_workout_log"
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var entryJSON = ProgramParser.workoutLogJSON(entry)
        if migrationApplied { entryJSON["watchShared"] = true }
        let payload: [String: Any] = migrationApplied
            ? ["p_entry": entryJSON]
            : ["p_client": clientId, "p_entry": entryJSON]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        _ = try await send(request)
    }

    func workoutLogJSON(_ entry: WorkoutLogEntry) -> [String: Any] {
        ProgramParser.workoutLogJSON(entry)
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
            URLQueryItem(name: "select", value: "exercise_name,set_num,reps,weight,reps_at,weight_at,ended_at,attempt_id,time_text,time_at,distance_text,distance_at,revision"),
        ]
        request.url = components.url
        do {
            let data = try await send(request)
            let legacy = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
            if migrationApplied {
                var shared = URLComponents(url: base.appendingPathComponent("rest/v1/watch_live_sets"), resolvingAgainstBaseURL: false)!
                shared.queryItems = [
                    URLQueryItem(name: "client_id", value: "eq.\(clientId)"),
                    URLQueryItem(name: "day_id", value: "eq.\(dayId)"),
                    URLQueryItem(name: "log_date", value: "eq.\(date)"),
                    URLQueryItem(name: "select", value: "exercise_name,set_num,reps,weight,reps_at,weight_at,ended_at,attempt_id,time_text,time_at,distance_text,distance_at,revision"),
                ]
                var sharedRequest = request
                sharedRequest.url = shared.url
                if let sharedData = try? await send(sharedRequest),
                   let sharedRows = try? JSONSerialization.jsonObject(with: sharedData) as? [[String: Any]] {
                    // Coach rows written before the watch attempt opened stay
                    // on the legacy table until the first shared write adopts them.
                    return legacy + sharedRows
                }
            }
            return legacy
        } catch let failure as BackendFailure where failure.outcome == .rejected || failure.outcome == .missingFunction {
            components.queryItems = [
                URLQueryItem(name: "client_id", value: "eq.\(clientId)"),
                URLQueryItem(name: "day_id", value: "eq.\(dayId)"),
                URLQueryItem(name: "program_id", value: "eq.\(programId)"),
                URLQueryItem(name: "log_date", value: "eq.\(date)"),
                URLQueryItem(name: "select", value: "exercise_name,set_num,reps,weight,reps_at,weight_at,ended_at"),
            ]
            request.url = components.url
            let data = try await send(request)
            migrationApplied = false
            return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        }
    }

    func flush(ops: [OutboxOp], accessToken: String) async throws {
        for op in ops {
            try await upsert(op: op, accessToken: accessToken, includeAttempt: true)
        }
    }

    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws {
        if includeAttempt {
            var request = URLRequest(url: base.appendingPathComponent("rest/v1/rpc/watch_upsert_own_set"))
            request.httpMethod = "POST"
            request.setValue(publishableKey, forHTTPHeaderField: "apikey")
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = [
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
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            _ = try await send(request)
            migrationApplied = true
            return
        }
        var request = URLRequest(url: base.appendingPathComponent("rest/v1/rpc/upsert_live_set"))
        request.httpMethod = "POST"
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "p_client": op.clientId,
            "p_date": op.date,
            "p_day": op.dayId,
            "p_program": op.programId,
            "p_exercise": op.exerciseId,
            "p_set": op.setNum,
            "p_field": op.field,
            "p_value": op.value ?? NSNull(),
            "p_at": WatchTimestamp.string(from: op.at),
        ]
        if includeAttempt {
            body["p_attempt"] = op.attemptId
            if op.field == "time" || op.field == "distance" {
                body["p_text"] = op.text ?? NSNull()
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            _ = try await send(request)
            if includeAttempt { migrationApplied = true }
        } catch let failure as BackendFailure where failure.outcome == .missingFunction && includeAttempt {
            if op.field == "reps" || op.field == "weight" {
                try await upsert(op: op, accessToken: accessToken, includeAttempt: false)
            } else {
                throw failure
            }
        }
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw BackendFailure(outcome: .network, body: "network")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = String(data: data, encoding: .utf8) ?? ""
        let outcome = HTTPOutcome.classify(status: status, body: body)
        guard outcome.isSuccess else {
            throw BackendFailure(outcome: outcome, status: status, body: body)
        }
        return data
    }
}
