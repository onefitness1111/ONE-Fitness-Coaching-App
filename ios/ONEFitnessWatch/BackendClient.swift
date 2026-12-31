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
    private var liveAttemptId = ""

    func rememberAttempt(_ attemptId: String) {
        if !attemptId.isEmpty { liveAttemptId = attemptId }
    }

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

    /// Read-only library fetch. Equipment lives on `data.equipmentIds`.
    func loadExerciseLibrary(accessToken: String) async throws -> ExerciseLibrary {
        var request = URLRequest(url: base.appendingPathComponent("rest/v1/exercises"))
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "select", value: "id,data"),
        ]
        request.url = components.url
        let data = try await send(request)
        let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return ExerciseLibrary.parse(rows: rows)
    }

    func verifiedUserId(accessToken: String) async throws -> String {
        var request = URLRequest(url: base.appendingPathComponent("auth/v1/user"))
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let data = try await send(request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["id"] as? String) ?? ""
    }

    func refreshCapability(accessToken: String, force: Bool = false) async {
        if capabilityChecked && !force { return }
        var request = URLRequest(url: base.appendingPathComponent(WatchSyncRequests.capabilityPath()))
        request.httpMethod = "POST"
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        do {
            let data = try await send(request)
            let text = String(data: data, encoding: .utf8) ?? ""
            migrationApplied = text.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
            capabilityChecked = true
        } catch let failure as BackendFailure where WatchSyncRequests.capabilityMissing(status: failure.status, body: failure.body) {
            migrationApplied = false
            capabilityChecked = true
        } catch {
            // Uncertain capability fails closed. Keep local work queued.
            migrationApplied = false
            capabilityChecked = false
        }
    }

    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {
        await refreshCapability(accessToken: accessToken)
        guard migrationApplied else {
            throw BackendFailure(outcome: .missingFunction, body: "Watch sync is not available yet.")
        }
        var request = URLRequest(url: base.appendingPathComponent(WatchSyncRequests.ownLogPath()))
        request.httpMethod = "POST"
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: WatchSyncRequests.ownLogBody(entry))
        _ = try await send(request)
    }

    func workoutLogJSON(_ entry: WorkoutLogEntry) -> [String: Any] {
        ProgramParser.workoutLogJSON(entry)
    }

    func loadLiveSets(clientId: String, dayId: String, programId: String, date: String, accessToken: String) async throws -> [[String: Any]] {
        await refreshCapability(accessToken: accessToken)
        var request = URLRequest(url: base.appendingPathComponent("rest/v1/live_set_logs"))
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        components.queryItems = WatchSyncRequests.legacyLiveQuery(clientId: clientId, dayId: dayId, programId: programId, date: date)
        request.url = components.url
        guard migrationApplied else {
            let data = try await send(request)
            return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        }
        guard !liveAttemptId.isEmpty else { return [] }
        var shared = URLComponents(url: base.appendingPathComponent("rest/v1/watch_live_sets"), resolvingAgainstBaseURL: false)!
        shared.queryItems = WatchSyncRequests.watchLiveQuery(clientId: clientId, dayId: dayId, date: date, attemptId: liveAttemptId)
        request.url = shared.url
        let sharedData = try await send(request)
        return (try JSONSerialization.jsonObject(with: sharedData) as? [[String: Any]]) ?? []
    }

    func openAttempt(clientId: String, date: String, dayId: String, accessToken: String) async throws -> String {
        await refreshCapability(accessToken: accessToken)
        guard migrationApplied else { return "" }
        var request = URLRequest(url: base.appendingPathComponent(WatchSyncRequests.openAttemptPath()))
        request.httpMethod = "POST"
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "p_client": clientId, "p_date": date, "p_day": dayId,
        ])
        let data = try await send(request)
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\"\n ")) ?? ""
        if !text.isEmpty && text != "null" { rememberAttempt(text) }
        return text == "null" ? "" : text
    }

    func startAttempt(clientId: String, date: String, dayId: String, programId: String, attemptId: String, accessToken: String) async throws -> String {
        await refreshCapability(accessToken: accessToken)
        guard migrationApplied else { return attemptId }
        var request = URLRequest(url: base.appendingPathComponent(WatchSyncRequests.startAttemptPath()))
        request.httpMethod = "POST"
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: WatchSyncRequests.startAttemptBody(
            clientId: clientId, date: date, dayId: dayId, programId: programId, attemptId: attemptId,
            startedAt: ISO8601DateFormatter().string(from: Date())
        ))
        let data = try await send(request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let canonical = WatchSyncRequests.canonicalAttemptId(json)
        if !canonical.isEmpty { rememberAttempt(canonical) }
        return canonical.isEmpty ? attemptId : canonical
    }

    func endAttempt(attemptId: String, accessToken: String) async throws {
        await refreshCapability(accessToken: accessToken)
        guard migrationApplied, !attemptId.isEmpty else { return }
        var request = URLRequest(url: base.appendingPathComponent(WatchSyncRequests.endAttemptPath()))
        request.httpMethod = "POST"
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["p_attempt_id": attemptId])
        _ = try await send(request)
    }

    func flush(ops: [OutboxOp], accessToken: String) async throws {
        for op in ops {
            try await upsert(op: op, accessToken: accessToken, includeAttempt: true)
        }
    }

    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws -> [String: Any]? {
        await refreshCapability(accessToken: accessToken)
        guard migrationApplied else {
            throw BackendFailure(outcome: .missingFunction, body: "Watch sync is not available yet.")
        }
        rememberAttempt(op.attemptId)
        var request = URLRequest(url: base.appendingPathComponent(WatchSyncRequests.ownSetPath()))
        request.httpMethod = "POST"
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: WatchSyncRequests.ownSetBody(op))
        let data = try await send(request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let canonical = WatchSyncRequests.canonicalAttemptId(json)
        if !canonical.isEmpty { liveAttemptId = canonical }
        return json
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
