import Foundation

/// Watch and phone timestamps keep fractional seconds so a later edit is
/// never rounded onto the same second as the value it replaces.
public enum WatchTimestamp {
    public static func string(from date: Date) -> String {
        fractional.string(from: date)
    }

    public static func date(from raw: Any?) -> Date? {
        guard let text = raw as? String, !text.isEmpty else { return nil }
        return fractional.date(from: text) ?? whole.date(from: text) ?? isoFallback(text)
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let whole: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func isoFallback(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXXXX"
        if let date = formatter.date(from: text) { return date }
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        return formatter.date(from: text)
    }
}
