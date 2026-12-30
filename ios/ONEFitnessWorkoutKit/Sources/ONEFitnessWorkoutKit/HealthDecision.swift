import Foundation

public enum WatchActivityKind: String, Equatable, Sendable {
    case traditionalStrengthTraining
    case boxing
}

public protocol WatchHealthRecording: AnyObject {
    func start(attemptId: String, activity: WatchActivityKind)
    func end(attemptId: String)
    func recover()
    var recordedAttemptIds: [String] { get }
}

public enum HealthDecision {
    public static func activity(for day: ProgramDay?) -> WatchActivityKind {
        day?.boxing != nil ? .boxing : .traditionalStrengthTraining
    }

    /// A finish on either device records the attempt once. A second end for
    /// the same attempt is ignored.
    public static func shouldRecord(attemptId: String, alreadySaved: Set<String>, phoneAlreadySaved: Bool) -> Bool {
        guard !attemptId.isEmpty else { return false }
        if phoneAlreadySaved { return false }
        return !alreadySaved.contains(attemptId)
    }
}

public final class MemoryHealthRecorder: WatchHealthRecording {
    public private(set) var starts: [(String, WatchActivityKind)] = []
    public private(set) var ends: [String] = []
    public private(set) var recoveries = 0
    public private(set) var recordedAttemptIds: [String] = []
    public var phoneSaved: Set<String> = []

    public init() {}

    public func start(attemptId: String, activity: WatchActivityKind) {
        starts.append((attemptId, activity))
    }

    public func end(attemptId: String) {
        ends.append(attemptId)
        if HealthDecision.shouldRecord(attemptId: attemptId, alreadySaved: Set(recordedAttemptIds), phoneAlreadySaved: phoneSaved.contains(attemptId)) {
            recordedAttemptIds.append(attemptId)
        }
    }

    public func recover() {
        recoveries += 1
    }
}
