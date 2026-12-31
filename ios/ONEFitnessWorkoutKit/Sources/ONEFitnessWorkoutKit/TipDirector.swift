import Foundation

/// One contextual watch tip. Shown only when the matching action is first relevant.
public enum WatchTip: String, Codable, CaseIterable, Hashable, Sendable {
    case homeStart
    case chooseDay
    case resume
    case swipeExercises
    case crownAdjust
    case crownReps
    case crownWeight
    case holdRecall
    case holdHistory
    case holdPrevious
    case logSet
    case restAlert
    case skipRest
    case finalSet
    case supersetCrown
    case supersetTransition
    case unilateral
    case timed
    case cardioDistance
    case boxing
    case undo
    case revisitSet
    case metricsSwipe
    case pause
    case finishEarly
    case summary
    case offline
    case synced

    public var title: String {
        switch self {
        case .homeStart: return "Start"
        case .chooseDay: return "Days"
        case .resume: return "Resume"
        case .swipeExercises: return "Exercises"
        case .crownAdjust: return "Crown"
        case .crownReps: return "Reps"
        case .crownWeight: return "Weight"
        case .holdRecall: return "Hold"
        case .holdHistory: return "Last workout"
        case .holdPrevious: return "Previous set"
        case .logSet: return "Log Set"
        case .restAlert: return "Rest"
        case .skipRest: return "Skip Rest"
        case .finalSet: return "Next exercise"
        case .supersetCrown: return "Superset"
        case .supersetTransition: return "Alternate"
        case .unilateral: return "Each side"
        case .timed: return "Timer"
        case .cardioDistance: return "Distance"
        case .boxing: return "Rounds"
        case .undo: return "Undo"
        case .revisitSet: return "Edit a set"
        case .metricsSwipe: return "Metrics"
        case .pause: return "Pause"
        case .finishEarly: return "Finish"
        case .summary: return "Saved"
        case .offline: return "Offline"
        case .synced: return "Synced"
        }
    }

    public var sentence: String {
        switch self {
        case .homeStart: return "Start your next workout."
        case .chooseDay: return "Choose any workout day."
        case .resume: return "Continue where you left off."
        case .swipeExercises: return "Swipe to change exercises."
        case .crownAdjust: return "Turn the Crown to adjust reps or weight."
        case .crownReps: return "Turn to adjust reps."
        case .crownWeight: return "Turn to adjust weight."
        case .holdRecall: return "Hold a box to recall a previous value."
        case .holdHistory: return "Hold to recall your last workout."
        case .holdPrevious: return "Hold to repeat the previous set."
        case .logSet: return "Tap to log your set."
        case .restAlert: return "Your watch alerts you when rest ends."
        case .skipRest: return "Tap to skip remaining rest."
        case .finalSet: return "Last set? On to the next exercise."
        case .supersetCrown: return "Turn to view the paired exercise."
        case .supersetTransition: return "Alternate exercises before resting."
        case .unilateral: return "Log each side separately."
        case .timed: return "Tap to start your timer."
        case .cardioDistance: return "Turn to enter distance."
        case .boxing: return "Track each round."
        case .undo: return "Undo your last entry."
        case .revisitSet: return "Revisit and edit any logged set."
        case .metricsSwipe: return "Swipe vertically for live metrics."
        case .pause: return "Pause and resume anytime."
        case .finishEarly: return "Finish and save your progress."
        case .summary: return "Your workout has been saved."
        case .offline: return "Keep training. Your entries are saved here."
        case .synced: return "Your workout is synced."
        }
    }

    /// Crown tutorials sit on the right edge, beside the physical Digital Crown.
    public var usesCrownDemo: Bool {
        isFullScreen && gesture == .crown
    }

    /// Full-screen only for gestures that are easy to miss.
    public var isFullScreen: Bool {
        switch self {
        case .swipeExercises, .metricsSwipe, .crownAdjust, .holdRecall, .supersetCrown:
            return true
        default:
            return false
        }
    }

    public var gesture: TipGesture {
        switch self {
        case .swipeExercises: return .swipeHorizontal
        case .metricsSwipe: return .swipeVertical
        case .crownAdjust, .crownReps, .crownWeight, .supersetCrown, .cardioDistance: return .crown
        case .holdRecall, .holdHistory, .holdPrevious: return .hold
        case .restAlert: return .haptic
        case .supersetTransition, .unilateral, .finalSet, .summary: return .transition
        case .offline: return .offline
        case .synced: return .check
        default: return .tap
        }
    }
}

public enum TipGesture: String, Sendable {
    case tap, hold, crown, swipeHorizontal, swipeVertical, haptic, transition, offline, check
}

/// Snapshot of the live workout. Tips read this and never write back.
public struct TipMoment: Equatable, Sendable {
    public var screen: String
    public var hasActiveWorkout: Bool
    public var editingField: String?
    public var setNum: Int
    public var prescribedSets: Int
    public var hasHistoryRecall: Bool
    public var hasPreviousSetRecall: Bool
    public var draftLooksValid: Bool
    public var restRunning: Bool
    public var isSuperset: Bool
    public var justLoggedSupersetA: Bool
    public var isUnilateral: Bool
    public var logKind: ExerciseLogKind?
    public var hasDistance: Bool
    public var canUndo: Bool
    public var hasCompletedSet: Bool
    public var justFinishedSet: Bool
    public var justFinishedWorkout: Bool
    public var offline: Bool
    public var syncStatus: SyncStatus
    public var timedExerciseRunning: Bool
    public var boxingTimerRunning: Bool

    public init(
        screen: String,
        hasActiveWorkout: Bool = false,
        editingField: String? = nil,
        setNum: Int = 1,
        prescribedSets: Int = 3,
        hasHistoryRecall: Bool = false,
        hasPreviousSetRecall: Bool = false,
        draftLooksValid: Bool = false,
        restRunning: Bool = false,
        isSuperset: Bool = false,
        justLoggedSupersetA: Bool = false,
        isUnilateral: Bool = false,
        logKind: ExerciseLogKind? = nil,
        hasDistance: Bool = false,
        canUndo: Bool = false,
        hasCompletedSet: Bool = false,
        justFinishedSet: Bool = false,
        justFinishedWorkout: Bool = false,
        offline: Bool = false,
        syncStatus: SyncStatus = .savedLocally,
        timedExerciseRunning: Bool = false,
        boxingTimerRunning: Bool = false
    ) {
        self.screen = screen
        self.hasActiveWorkout = hasActiveWorkout
        self.editingField = editingField
        self.setNum = setNum
        self.prescribedSets = prescribedSets
        self.hasHistoryRecall = hasHistoryRecall
        self.hasPreviousSetRecall = hasPreviousSetRecall
        self.draftLooksValid = draftLooksValid
        self.restRunning = restRunning
        self.isSuperset = isSuperset
        self.justLoggedSupersetA = justLoggedSupersetA
        self.isUnilateral = isUnilateral
        self.logKind = logKind
        self.hasDistance = hasDistance
        self.canUndo = canUndo
        self.hasCompletedSet = hasCompletedSet
        self.justFinishedSet = justFinishedSet
        self.justFinishedWorkout = justFinishedWorkout
        self.offline = offline
        self.syncStatus = syncStatus
        self.timedExerciseRunning = timedExerciseRunning
        self.boxingTimerRunning = boxingTimerRunning
    }
}

/// First-use tip queue. One tip at a time. Never mutates workout state.
public final class TipDirector: @unchecked Sendable {
    public private(set) var dismissed: Set<WatchTip>
    public private(set) var skipAll: Bool
    public private(set) var current: WatchTip?
    public private(set) var hint: WatchTip?
    public private(set) var deferred: [WatchTip]
    public private(set) var replayTip: WatchTip?
    public private(set) var fullScreenGapOpen: Bool
    private var lastMomentKey: String?
    private var gapMomentKey: String?

    public init(dismissed: Set<WatchTip> = [], skipAll: Bool = false) {
        self.dismissed = dismissed
        self.skipAll = skipAll
        self.current = nil
        self.hint = nil
        self.deferred = []
        self.replayTip = nil
        self.fullScreenGapOpen = true
        self.lastMomentKey = nil
        self.gapMomentKey = nil
    }

    public var seen: Set<WatchTip> { dismissed }

    /// Tips shown in Help. Legacy split crown/hold cases stay decodable but are not listed.
    public static var helpTips: [WatchTip] {
        WatchTip.allCases.filter { tip in
            switch tip {
            case .crownReps, .crownWeight, .holdHistory, .holdPrevious: return false
            default: return true
            }
        }
    }

    /// Tips never pause rest, boxing, or a timed exercise clock.
    public var mayTouchTimers: Bool { false }
    public var mayEditInputs: Bool { false }
    public var mayLogSets: Bool { false }

    public func consider(_ moment: TipMoment) {
        if let replayTip {
            let timerActive = moment.timedExerciseRunning || moment.boxingTimerRunning || moment.restRunning
            if timerActive {
                current = nil
                hint = nil
                return
            }
            if replayTip.isFullScreen {
                current = replayTip
                hint = nil
            } else {
                hint = replayTip
                current = nil
            }
            return
        }
        if skipAll {
            current = nil
            hint = nil
            return
        }
        let timerActive = moment.timedExerciseRunning || moment.boxingTimerRunning || moment.restRunning
        let candidates = Self.triggers(for: moment).filter { !dismissed.contains($0) }
        let fullScreens = candidates.filter(\.isFullScreen)
        let hints = candidates.filter { !$0.isFullScreen }
        let key = Self.momentKey(moment)
        lastMomentKey = key
        if !fullScreenGapOpen, gapMomentKey != key {
            fullScreenGapOpen = true
            gapMomentKey = nil
        }

        if timerActive {
            // Hide a covering tile without dismissing it, so it can return after the clock.
            current = nil
        } else if current != nil {
            for tip in fullScreens where tip != current && !deferred.contains(tip) {
                deferred.append(tip)
            }
        } else if !fullScreenGapOpen {
            for tip in fullScreens where !deferred.contains(tip) {
                deferred.append(tip)
            }
        } else if let next = fullScreens.first {
            current = next
            fullScreenGapOpen = false
            for tip in fullScreens.dropFirst() where !deferred.contains(tip) {
                deferred.append(tip)
            }
        } else {
            presentDeferred(moment)
        }

        if let shown = hint, dismissed.contains(shown) || !hints.contains(shown) {
            hint = hints.first
        } else if hint == nil {
            hint = hints.first
        }
    }

    public func dismissCurrent() {
        if replayTip != nil {
            self.replayTip = nil
            current = nil
            hint = nil
            return
        }
        if let current {
            dismissed.insert(current)
            fullScreenGapOpen = false
            gapMomentKey = lastMomentKey
        }
        current = nil
    }

    public func dismissHint() {
        if let hint {
            dismissed.insert(hint)
        }
        hint = nil
    }

    public func skipAllTips() {
        skipAll = true
        dismissed.formUnion(WatchTip.allCases)
        deferred.removeAll()
        current = nil
        hint = nil
        replayTip = nil
    }

    public func replay(_ tip: WatchTip) {
        replayTip = tip
        if tip.isFullScreen {
            current = tip
            hint = nil
        } else {
            hint = tip
            current = nil
        }
    }

    public func resetAll() {
        dismissed.removeAll()
        skipAll = false
        deferred.removeAll()
        current = nil
        hint = nil
        replayTip = nil
        fullScreenGapOpen = true
        lastMomentKey = nil
        gapMomentKey = nil
    }

    public func presentDeferred(_ moment: TipMoment) {
        guard current == nil, !skipAll, fullScreenGapOpen else { return }
        if moment.timedExerciseRunning || moment.boxingTimerRunning || moment.restRunning { return }
        deferred.removeAll { dismissed.contains($0) || !$0.isFullScreen }
        let relevant = deferred.filter { Self.triggers(for: moment).contains($0) }
        if let next = relevant.first {
            deferred.removeAll { $0 == next }
            current = next
            fullScreenGapOpen = false
        }
    }

    public static func triggers(for moment: TipMoment) -> [WatchTip] {
        var tips: [WatchTip] = []
        switch moment.screen {
        case "home":
            if moment.hasActiveWorkout { tips.append(.resume) }
            else { tips.append(.homeStart) }
        case "choose":
            tips.append(.chooseDay)
        case "exercise":
            if moment.editingField == "reps" || moment.editingField == "weight" {
                tips.append(.crownAdjust)
            }
            if moment.editingField == "distance" { tips.append(.cardioDistance) }
            if moment.restRunning {
                tips.append(.restAlert)
                tips.append(.skipRest)
            }
            if moment.justLoggedSupersetA { tips.append(.supersetTransition) }
            if moment.isSuperset && moment.editingField == nil { tips.append(.supersetCrown) }
            if moment.isUnilateral { tips.append(.unilateral) }
            if moment.logKind == .timed { tips.append(.timed) }
            if moment.logKind == .boxing { tips.append(.boxing) }
            if moment.editingField == nil && (
                (moment.setNum <= 1 && moment.hasHistoryRecall) ||
                (moment.setNum > 1 && moment.hasPreviousSetRecall)
            ) {
                tips.append(.holdRecall)
            }
            if moment.draftLooksValid && moment.editingField == nil { tips.append(.logSet) }
            if moment.canUndo { tips.append(.undo) }
            if moment.hasCompletedSet { tips.append(.revisitSet) }
            if moment.justFinishedSet && moment.setNum >= moment.prescribedSets {
                tips.append(.finalSet)
            }
            tips.append(.swipeExercises)
        case "metrics":
            tips.append(.metricsSwipe)
        case "pause":
            tips.append(.pause)
        case "finish":
            tips.append(.finishEarly)
        case "summary":
            if moment.justFinishedWorkout {
                if moment.syncStatus == .synced {
                    tips.append(.summary)
                    tips.append(.synced)
                } else {
                    tips.append(.summary)
                    if moment.offline || moment.syncStatus != .synced {
                        tips.append(.offline)
                    }
                }
            }
        default:
            break
        }
        if moment.offline && moment.screen != "summary" {
            tips.append(.offline)
        }
        if moment.syncStatus == .synced && moment.screen == "summary" && !tips.contains(.synced) {
            tips.append(.synced)
        }
        // Never claim synced while still pending or only saved locally.
        if moment.syncStatus != .synced {
            tips.removeAll { $0 == .synced }
        }
        return tips
    }

    private static func momentKey(_ moment: TipMoment) -> String {
        [
            moment.screen,
            moment.editingField ?? "",
            String(moment.setNum),
            moment.restRunning ? "rest" : "go",
            moment.isSuperset ? "ss" : "solo",
        ].joined(separator: "|")
    }
}

public struct TipMemory: Codable, Equatable, Sendable {
    public var dismissed: [String]
    public var skipAll: Bool

    public init(dismissed: [String] = [], skipAll: Bool = false) {
        self.dismissed = dismissed
        self.skipAll = skipAll
    }
}
