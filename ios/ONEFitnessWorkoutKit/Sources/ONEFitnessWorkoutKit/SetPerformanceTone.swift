import Foundation

/// Outline and numeral tone for a confirmed watch set value.
public enum SetPerformanceTone: String, Equatable, Sendable {
    case none
    case red
    case yellow
    case green
    case doubleGreen
}

/// Watch set colors. Weight uses the coach's pound bands, compared in
/// canonical pounds even when the watch displays kilograms.
///
/// The iPhone set grid does not use these bands. Its weight cell is red
/// for any weight below the last or suggested load, gray when it matches,
/// and green with a green number when it is higher. Its reps cell only
/// turns on when reps meet or beat the target. There is no reps red band
/// in the app, so a reps value under the suggestion is yellow.
public enum SetPerformanceColor {
    public static func weightTone(enteredLbs: Double?, suggestedLbs: Double?, confirmed: Bool) -> SetPerformanceTone {
        guard confirmed, let enteredLbs, let suggestedLbs, suggestedLbs > 0 else { return .none }
        let delta = suggestedLbs - enteredLbs
        if delta >= 20 { return .red }
        if delta >= 1 { return .yellow }
        if enteredLbs > suggestedLbs { return .doubleGreen }
        return .green
    }

    /// ASSIST colors invert the weight bands. More assist is worse, so a
    /// lower value is the one that earns double green. Zero is a real value.
    public static func assistTone(enteredLbs: Double?, suggestedLbs: Double?, confirmed: Bool) -> SetPerformanceTone {
        guard confirmed, let enteredLbs, let suggestedLbs, enteredLbs >= 0, suggestedLbs >= 0 else { return .none }
        let delta = enteredLbs - suggestedLbs
        if delta >= 20 { return .red }
        if delta >= 1 { return .yellow }
        if enteredLbs < suggestedLbs { return .doubleGreen }
        return .green
    }

    public static func repsTone(entered: Int?, suggested: Int?, confirmed: Bool) -> SetPerformanceTone {
        guard confirmed, let entered, let suggested, suggested > 0 else { return .none }
        if entered > suggested { return .doubleGreen }
        if entered == suggested { return .green }
        return .yellow
    }
}
