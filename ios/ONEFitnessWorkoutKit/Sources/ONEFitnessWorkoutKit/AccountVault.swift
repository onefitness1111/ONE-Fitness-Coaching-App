import Foundation

public protocol WatchStorage: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
    func string(forKey key: String) -> String?
    func set(_ value: String?, forKey key: String)
    func remove(forKey key: String)
}

public final class MemoryStorage: WatchStorage {
    private var values: [String: Any] = [:]
    public init() {}
    public func data(forKey key: String) -> Data? { values[key] as? Data }
    public func set(_ data: Data?, forKey key: String) {
        if let data { values[key] = data } else { values.removeValue(forKey: key) }
    }
    public func string(forKey key: String) -> String? { values[key] as? String }
    public func set(_ value: String?, forKey key: String) {
        if let value { values[key] = value } else { values.removeValue(forKey: key) }
    }
    public func remove(forKey key: String) { values.removeValue(forKey: key) }
}

/// Account-bound disk keys. Unsynced work stays under the client that made it.
/// Re-fetchable program and history caches are dropped from memory on sign-out.
public struct AccountVault {
    public var storage: WatchStorage
    public let sessionKey = "onefitness.watch.session.v1"
    public let programKey = "onefitness.watch.programs.v1"
    public let outboxKey = "onefitness.watch.outbox.v1"
    public let prefsKey = "onefitness.watch.prefs.v1"
    public let clientKey = "onefitness.watch.client"
    public let pendingStartKey = "onefitness.watch.pendingStart.v1"
    public let libraryKey = "onefitness.watch.exerciseLibrary.v1"

    public init(storage: WatchStorage) {
        self.storage = storage
    }

    public func scoped(_ base: String, clientId: String) -> String {
        clientId.isEmpty ? base : "\(base).\(clientId)"
    }

    public func saveClientId(_ clientId: String) {
        storage.set(clientId, forKey: clientKey)
    }

    public func loadClientId() -> String {
        storage.string(forKey: clientKey) ?? ""
    }

    public func saveSnapshot(_ snapshot: SessionSnapshot, clientId: String) {
        guard !clientId.isEmpty, let data = try? JSONEncoder().encode(snapshot) else { return }
        storage.set(data, forKey: scoped(sessionKey, clientId: clientId))
    }

    public func loadSnapshot(clientId: String) -> SessionSnapshot? {
        guard let data = storage.data(forKey: scoped(sessionKey, clientId: clientId)) else { return nil }
        return try? JSONDecoder().decode(SessionSnapshot.self, from: data)
    }

    public func saveOutbox(_ queue: OutboxQueue) {
        guard !queue.clientId.isEmpty, let data = try? JSONEncoder().encode(queue) else { return }
        storage.set(data, forKey: scoped(outboxKey, clientId: queue.clientId))
    }

    public func loadOutbox(clientId: String) -> OutboxQueue {
        guard let data = storage.data(forKey: scoped(outboxKey, clientId: clientId)),
              let queue = try? JSONDecoder().decode(OutboxQueue.self, from: data) else {
            return OutboxQueue(clientId: clientId)
        }
        return queue
    }

    public func savePrograms(_ programs: [SavedProgram], history: [WorkoutLogEntry], clientId: String) {
        guard !clientId.isEmpty else { return }
        if let data = try? JSONEncoder().encode(programs) {
            storage.set(data, forKey: scoped(programKey, clientId: clientId))
        }
        if let data = try? JSONEncoder().encode(history) {
            storage.set(data, forKey: scoped(programKey, clientId: clientId) + ".history")
        }
    }

    public func loadPrograms(clientId: String) -> [SavedProgram] {
        guard let data = storage.data(forKey: scoped(programKey, clientId: clientId)) else { return [] }
        return (try? JSONDecoder().decode([SavedProgram].self, from: data)) ?? []
    }

    public func loadHistory(clientId: String) -> [WorkoutLogEntry] {
        guard let data = storage.data(forKey: scoped(programKey, clientId: clientId) + ".history") else { return [] }
        return (try? JSONDecoder().decode([WorkoutLogEntry].self, from: data)) ?? []
    }

    public func savePrefs(_ prefs: WeightLoggingPrefs, clientId: String) {
        guard !clientId.isEmpty, let data = try? JSONEncoder().encode(prefs) else { return }
        storage.set(data, forKey: scoped(prefsKey, clientId: clientId))
    }

    public func loadPrefs(clientId: String) -> WeightLoggingPrefs? {
        guard let data = storage.data(forKey: scoped(prefsKey, clientId: clientId)) else { return nil }
        return try? JSONDecoder().decode(WeightLoggingPrefs.self, from: data)
    }

    public func savePendingStart(_ start: PendingStart) {
        guard !start.clientId.isEmpty, let data = try? JSONEncoder().encode(start) else { return }
        storage.set(data, forKey: scoped(pendingStartKey, clientId: start.clientId))
    }

    public func loadPendingStart(clientId: String) -> PendingStart? {
        guard let data = storage.data(forKey: scoped(pendingStartKey, clientId: clientId)) else { return nil }
        return try? JSONDecoder().decode(PendingStart.self, from: data)
    }

    public func clearPendingStart(clientId: String) {
        storage.remove(forKey: scoped(pendingStartKey, clientId: clientId))
    }

    /// Library equipment is shared across accounts. Cache it for offline use.
    public func saveLibrary(_ library: ExerciseLibrary) {
        guard let data = try? JSONEncoder().encode(library) else { return }
        storage.set(data, forKey: libraryKey)
    }

    public func loadLibrary() -> ExerciseLibrary {
        guard let data = storage.data(forKey: libraryKey),
              let library = try? JSONDecoder().decode(ExerciseLibrary.self, from: data) else {
            return ExerciseLibrary()
        }
        return library
    }

    /// Sign-out hides this account. Disk copies stay bound to the client id.
    public func clearActiveClientMarker() {
        storage.remove(forKey: clientKey)
    }
}
