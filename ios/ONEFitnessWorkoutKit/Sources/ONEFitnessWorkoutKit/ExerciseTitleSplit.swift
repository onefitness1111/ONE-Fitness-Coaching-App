import Foundation

/// Splits a watch exercise title when the full name cannot stay on one line.
public enum ExerciseTitleSplit {
    public struct Lines: Equatable, Sendable {
        public var first: String
        public var second: String?

        public init(first: String, second: String? = nil) {
            self.first = first
            self.second = second
        }
    }

    private static let equipmentPhrases = [
        "smith machine",
        "ez bar",
        "ez-bar",
        "cable machine",
        "medicine ball",
        "dumbbell",
        "barbell",
        "kettlebell",
        "bodyweight",
        "machine",
        "cable",
        "band",
    ]

    private static let modifiers: Set<String> = [
        "incline", "decline", "flat", "seated", "standing",
    ]

    /// `fitsOneLine` is the caller's measurement at the bold title size.
    /// A name that fits stays on one line. Otherwise the split prefers
    /// equipment, then a following modifier, and never drops words.
    public static func lines(name: String, equipment: [String], fitsOneLine: Bool) -> Lines {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        if fitsOneLine || words.count < 2 {
            return Lines(first: trimmed)
        }
        if let split = equipmentSplit(words: words, equipment: equipment) {
            return split
        }
        return balancedSplit(words)
    }

    private static func equipmentSplit(words: [String], equipment: [String]) -> Lines? {
        let lowered = words.map { $0.lowercased() }
        if let phraseCount = leadingEquipmentCount(lowered) {
            return splitAfterEquipment(words: words, equipmentCount: phraseCount)
        }
        guard let label = equipmentLabel(equipment) else { return nil }
        var modifierCount = 0
        if let first = lowered.first, modifiers.contains(first) {
            modifierCount = 1
        }
        let movement = words.dropFirst(modifierCount).joined(separator: " ")
        guard !movement.isEmpty else { return nil }
        let head = modifierCount == 1 ? "\(label) \(words[0])" : label
        return Lines(first: head, second: capitalizedFirst(movement))
    }

    private static func splitAfterEquipment(words: [String], equipmentCount: Int) -> Lines? {
        var end = equipmentCount
        if end < words.count, modifiers.contains(words[end].lowercased()) {
            end += 1
        }
        guard end < words.count else { return nil }
        return Lines(
            first: words.prefix(end).joined(separator: " "),
            second: capitalizedFirst(words.dropFirst(end).joined(separator: " "))
        )
    }

    private static func leadingEquipmentCount(_ lowered: [String]) -> Int? {
        let joined = lowered.joined(separator: " ")
        for phrase in equipmentPhrases {
            if joined == phrase || joined.hasPrefix(phrase + " ") {
                return phrase.split(separator: " ").count
            }
        }
        return nil
    }

    private static func equipmentLabel(_ equipment: [String]) -> String? {
        let raw = equipment.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? nil : raw
    }

    private static func capitalizedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    private static func balancedSplit(_ words: [String]) -> Lines {
        var bestIndex = 1
        var bestDelta = Int.max
        for index in 1..<words.count {
            let left = words.prefix(index).joined(separator: " ").count
            let right = words.dropFirst(index).joined(separator: " ").count
            let delta = abs(left - right)
            if delta < bestDelta {
                bestDelta = delta
                bestIndex = index
            }
        }
        return Lines(
            first: words.prefix(bestIndex).joined(separator: " "),
            second: capitalizedFirst(words.dropFirst(bestIndex).joined(separator: " "))
        )
    }
}
