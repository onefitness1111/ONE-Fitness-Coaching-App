import Foundation

/// Timed-set logging: stop early, keep the actual elapsed seconds, and accept
/// a manually edited duration.
public enum TimedSetClock {
    public static func elapsedSeconds(prescribed: Int, remaining: Int) -> Int {
        max(1, prescribed - max(0, remaining))
    }

    public static func loggedSeconds(
        prescribed: Int,
        remaining: Int?,
        draftSeconds: Int?,
        timerRunning: Bool,
        timerStarted: Bool
    ) -> Int? {
        if let draftSeconds, draftSeconds > 0, !timerRunning {
            return draftSeconds
        }
        if timerRunning, let remaining {
            return elapsedSeconds(prescribed: prescribed, remaining: remaining)
        }
        if timerStarted, let remaining {
            return elapsedSeconds(prescribed: prescribed, remaining: remaining)
        }
        if let draftSeconds, draftSeconds > 0 {
            return draftSeconds
        }
        return nil
    }
}
