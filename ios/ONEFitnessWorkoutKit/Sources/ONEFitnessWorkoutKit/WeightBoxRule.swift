import Foundation

/// Coach Chris's watch rule for the weight box.
/// The iPhone grid always shows weight. The watch does not copy that.
///
/// Order:
/// 1. A prescribed weight, the word "weighted", or load equipment in the
///    name or library always shows the box. That wins over a plain movement,
///    so Cable crunch, Abdominal crunch machine, Weighted plank, Dumbbell
///    walking lunge, and Weighted back extension all get a box.
/// 2. Assisted, bodyweight, air, walking, plank, crunch, sit-up, cardio,
///    and boxing hide the box. Chin-ups and pull-ups show a box unless
///    they are assisted. Bench dips stay bodyweight with no box.
/// 3. Ambiguous defaults below are Coach Chris's current call and stay
///    easy to flip.
/// 4. Anything still unsure shows the box.
///
/// Loaded timed or distance work (farmer carry, suitcase carry, sled push)
/// keeps its timed or distance `logKind` so the timer and distance stay,
/// and the watch adds a weight box beside those inputs.
public enum WeightBoxRule {
    /// Coach Chris's current defaults. `true` shows the weight box.
    /// `false` hides it. Load equipment or the word "weighted" still wins
    /// over a `false`.
    /// Confirmed show: back extension, hip thrust, glute bridge, reverse
    /// lunge, lateral lunge, step-up, calf raise.
    /// Still listed so they stay easy to flip: leg curl, russian twist,
    /// bands, battle ropes.
    public static let ambiguousDefaults: [AmbiguousDefault] = [
        // Hide defaults come first so a band or battle-rope pairing does not
        // pick up a show default such as hip thrust.
        AmbiguousDefault(match: "resistance band", showsWeightBox: false),
        AmbiguousDefault(match: "banded", showsWeightBox: false),
        AmbiguousDefault(match: "band", showsWeightBox: false),
        AmbiguousDefault(match: "battle rope", showsWeightBox: false),
        AmbiguousDefault(match: "back extension", showsWeightBox: true),
        AmbiguousDefault(match: "hip thrust", showsWeightBox: true),
        AmbiguousDefault(match: "glute bridge", showsWeightBox: true),
        AmbiguousDefault(match: "reverse lunge", showsWeightBox: true),
        AmbiguousDefault(match: "lateral lunge", showsWeightBox: true),
        AmbiguousDefault(match: "step up", showsWeightBox: true),
        AmbiguousDefault(match: "calf raise", showsWeightBox: true),
        AmbiguousDefault(match: "leg curl", showsWeightBox: true),
        AmbiguousDefault(match: "russian twist", showsWeightBox: true),
    ]

    public struct AmbiguousDefault: Equatable, Sendable {
        public var match: String
        public var showsWeightBox: Bool

        public init(match: String, showsWeightBox: Bool) {
            self.match = match
            self.showsWeightBox = showsWeightBox
        }
    }

    /// Name and library load labels that always show a weight box.
    public static let loadNeedles = [
        "barbell", "dumbbell", "dumbell", "kettlebell", "kettle bell",
        "machine", "cable", "plate", "smith", "sled", "landmine",
        "trap bar", "hex bar", "ez bar", "ezbar", "ez curl",
        "medicine ball", "med ball", "weight plate",
    ]

    public static func showsWeightBox(
        name: String,
        equipment: [String],
        prescribedWeight: String? = nil
    ) -> Bool {
        // Assisted chin-ups and pull-ups use an ASSIST box, not a weight box.
        // Every other assisted movement still hides the box.
        if isAssisted(name) { return false }
        if hasWord(name, "weighted") {
            return true
        }
        // Chin-ups and pull-ups take added weight. Assisted versions already returned.
        if isChinUpOrPullUp(name) { return true }
        if nameHasLoad(name) {
            return true
        }
        // Cardio and boxing stay unloaded even when a program stores a level
        // such as "7+" in the weight field. A load word in the name still wins,
        // so Sled walk-out keeps its box.
        if isCardio(name: name, equipment: equipment) { return false }
        if isBoxing(name: name, equipment: equipment) { return false }
        if WorkoutRules.parseTargetWeight(prescribedWeight) != nil {
            return true
        }
        if isAirMovement(name) { return false }
        // Walking stays hidden unless the name itself names a load.
        // Library rows often list Dumbbell for a plain Walking lunge.
        if isWalkingMovement(name) { return false }
        if isPlainCore(name) { return false }
        if isBodyweightMovement(name) { return false }
        if libraryHasLoad(equipment) {
            return true
        }
        if let ambiguous = ambiguousDecision(name: name, equipment: equipment) {
            return ambiguous
        }
        if isUnloadedLibrary(equipment) { return false }
        return true
    }

    public static func showsWeightBox(_ exercise: ExercisePrescription) -> Bool {
        showsWeightBox(
            name: exercise.name,
            equipment: exercise.equipment,
            prescribedWeight: exercise.weight
        )
    }

    /// Assisted chin-up and assisted pull-up only. Assisted dip stays hidden.
    public static func showsAssistBox(name: String) -> Bool {
        isAssisted(name) && isChinUpOrPullUp(name)
    }

    public static func showsAssistBox(_ exercise: ExercisePrescription) -> Bool {
        showsAssistBox(name: exercise.name)
    }

    /// Whole-word "air". "Stair climber" must not match.
    public static func isAirMovement(_ name: String) -> Bool {
        hasWord(name, "air")
    }

    private static func nameHasLoad(_ name: String) -> Bool {
        containsLoadNeedle(name) || hasWord(name, "ez") || hasWord(name, "trap") || hasWord(name, "hex")
    }

    private static func libraryHasLoad(_ equipment: [String]) -> Bool {
        equipment.contains { item in
            if isAssisted(item) { return false }
            return containsLoadNeedle(item) || hasWord(item, "ez") || hasWord(item, "trap") || hasWord(item, "hex")
        }
    }

    private static func isAssisted(_ text: String) -> Bool {
        hasWord(text, "assisted")
    }

    private static func isChinUpOrPullUp(_ name: String) -> Bool {
        containsPhrase(name, "chin up")
            || containsPhrase(name, "chinup")
            || containsPhrase(name, "pull up")
            || containsPhrase(name, "pullup")
    }

    private static func isWalkingMovement(_ name: String) -> Bool {
        hasWord(name, "walking")
    }

    private static func isPlainCore(_ name: String) -> Bool {
        containsPhrase(name, "plank")
            || containsPhrase(name, "crunch")
            || containsPhrase(name, "sit up")
            || containsPhrase(name, "situp")
    }

    private static func isBodyweightMovement(_ name: String) -> Bool {
        let phrases = [
            "push up", "pushup",
            "dip", "burpee", "ab wheel", "dead bug", "bird dog", "dead hang",
            "hanging knee", "hanging leg", "box jump", "broad jump",
            "bear crawl", "mountain climber", "glute ham", "bodyweight",
        ]
        return phrases.contains { containsPhrase(name, $0) }
    }

    private static func isCardio(name: String, equipment: [String]) -> Bool {
        let phrases = [
            "elliptical", "treadmill", "rower", "rowing", "ski erg",
            "stair climber", "assault bike", "jump rope", "daily steps",
        ]
        let words = ["bike", "assault", "jog", "run", "walk", "cardio"]
        if phrases.contains(where: { containsPhrase(name, $0) }) {
            return true
        }
        if words.contains(where: { hasWord(name, $0) }) {
            return true
        }
        let cardioGear = [
            "bike", "elliptical", "treadmill", "rower", "ski erg",
            "stair climber", "assault bike",
        ]
        return equipment.contains { item in
            cardioGear.contains { containsPhrase(item, $0) }
        }
    }

    private static func isBoxing(name: String, equipment: [String]) -> Bool {
        if containsPhrase(name, "boxing") || containsPhrase(name, "jab")
            || containsPhrase(name, "hook") || containsPhrase(name, "uppercut")
            || containsPhrase(name, "heavy bag") || containsPhrase(name, "heavy-bag") {
            return true
        }
        return equipment.contains { containsPhrase($0, "boxing") }
    }

    private static func ambiguousDecision(name: String, equipment: [String]) -> Bool? {
        let haystacks = [name] + equipment
        for item in ambiguousDefaults {
            if haystacks.contains(where: { containsPhrase($0, item.match) || hasWord($0, item.match) }) {
                return item.showsWeightBox
            }
        }
        return nil
    }

    /// Library gear that is not a load. Used only after the named rules.
    private static func isUnloadedLibrary(_ equipment: [String]) -> Bool {
        guard !equipment.isEmpty else { return false }
        let unloaded = [
            "bodyweight", "mat", "pull up bar", "pull-up bar", "bench", "box",
            "cones", "agility ladder", "ab wheel", "boxing bag", "ghd",
            "back extension bench", "hip thrust bench", "preacher curl bench",
            "lifting platform", "squat rack", "foam roller",
        ]
        return equipment.allSatisfy { item in
            unloaded.contains { containsPhrase(item, $0) }
        }
    }

    private static func containsLoadNeedle(_ text: String) -> Bool {
        let normalized = normalize(text)
        return loadNeedles.contains { normalized.contains($0) }
    }

    private static func containsPhrase(_ text: String, _ phrase: String) -> Bool {
        normalize(text).contains(normalize(phrase))
    }

    static func hasWord(_ text: String, _ word: String) -> Bool {
        let normalized = normalize(text)
        let needle = normalize(word)
        guard !needle.isEmpty else { return false }
        let pattern = "(^|[^a-z0-9])\(NSRegularExpression.escapedPattern(for: needle))([^a-z0-9]|$)"
        return normalized.range(of: pattern, options: .regularExpression) != nil
    }

    static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
    }
}
