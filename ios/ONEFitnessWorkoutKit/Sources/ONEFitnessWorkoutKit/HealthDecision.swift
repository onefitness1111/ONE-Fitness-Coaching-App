import Foundation

public enum WatchActivityKind: String, Equatable, Sendable {
    case traditionalStrengthTraining
    case boxing
}

public protocol WatchHealthRecording: AnyObject {
    func start(attemptId: String, activity: WatchActivityKind)
    func end(attemptId: String)
    func discard(attemptId: String)
    func recover()
    var recordedAttemptIds: [String] { get }
}

public enum HealthDecision {
    public static func activity(for day: ProgramDay?) -> WatchActivityKind {
        if day?.boxing != nil { return .boxing }
        if day?.exercises.contains(where: { WorkoutRules.logKind($0) == .boxing }) == true {
            return .boxing
        }
        return .traditionalStrengthTraining
    }

    /// The watch is the only HealthKit writer. A finish records the attempt once.
    public static func shouldRecord(attemptId: String, alreadySaved: Set<String>) -> Bool {
        guard !attemptId.isEmpty else { return false }
        return !alreadySaved.contains(attemptId)
    }

    /// Finishing an older attempt must not clear a workout that has already started.
    public static func shouldClearActiveSession(activeAttemptId: String, endingAttemptId: String) -> Bool {
        activeAttemptId.isEmpty || activeAttemptId == endingAttemptId
    }
}

public final class MemoryHealthRecorder: WatchHealthRecording {
    public private(set) var starts: [(String, WatchActivityKind)] = []
    public private(set) var ends: [String] = []
    public private(set) var discards: [String] = []
    public private(set) var recoveries = 0
    public private(set) var recordedAttemptIds: [String] = []

    public init() {}

    public func start(attemptId: String, activity: WatchActivityKind) {
        starts.append((attemptId, activity))
    }

    public func end(attemptId: String) {
        ends.append(attemptId)
        if HealthDecision.shouldRecord(attemptId: attemptId, alreadySaved: Set(recordedAttemptIds)) {
            recordedAttemptIds.append(attemptId)
        }
    }

    public func discard(attemptId: String) {
        discards.append(attemptId)
    }

    public func recover() {
        recoveries += 1
    }
}
