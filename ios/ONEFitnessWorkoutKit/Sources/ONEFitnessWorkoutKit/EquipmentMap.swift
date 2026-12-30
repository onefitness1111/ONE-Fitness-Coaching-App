import Foundation

/// Watch equipment icons. The iPhone app can reuse this mapping later.
public enum EquipmentIcon: String, CaseIterable, Sendable, Equatable, Hashable {
    case barbell
    case ezBar
    case dumbbell
    case kettlebell
    case bench
    case cableMachine
    case step
    case pullUpBar
    case squatRack
    case smithMachine
    case machine
    case band
    case medicineBall
    case plate
    case trx
    case boxing
    case mat
    case treadmill
    case bike
    case rower

    public var displayName: String {
        switch self {
        case .barbell: return "Barbell"
        case .ezBar: return "EZ bar"
        case .dumbbell: return "Dumbbell"
        case .kettlebell: return "Kettlebell"
        case .bench: return "Bench"
        case .cableMachine: return "Cable machine"
        case .step: return "Step"
        case .pullUpBar: return "Pull-up bar"
        case .squatRack: return "Squat rack"
        case .smithMachine: return "Smith machine"
        case .machine: return "Machine"
        case .band: return "Band"
        case .medicineBall: return "Medicine ball"
        case .plate: return "Plate"
        case .trx: return "TRX"
        case .boxing: return "Boxing"
        case .mat: return "Mat"
        case .treadmill: return "Treadmill"
        case .bike: return "Bike"
        case .rower: return "Rower"
        }
    }

    public var accessibilityLabel: String { displayName }
}

public enum EquipmentMap {
    /// Library equipment wins. Name inference fills gaps only when the library
    /// list is empty, or when the name clearly adds a missing piece such as a step.
    /// Unknown equipment is skipped. Nothing matched means no icon row.
    public static func icons(
        equipment: [String],
        name: String,
        boxingDrill: Bool = false
    ) -> [EquipmentIcon] {
        var icons: [EquipmentIcon] = []
        for item in equipment {
            if let icon = icon(forEquipment: item) {
                append(icon, to: &icons)
            }
        }
        if boxingDrill {
            append(.boxing, to: &icons)
        }
        let inferred = iconsFromName(name)
        if icons.isEmpty {
            icons = inferred
        } else {
            for icon in inferred where shouldAddNameExtra(icon, name: name, existing: icons) {
                append(icon, to: &icons)
            }
        }
        return icons
    }

    /// One primary glyph for the exercise meta row. Bench press shows the bar,
    /// not the bench, when both are present.
    public static func primaryIcon(
        equipment: [String],
        name: String,
        boxingDrill: Bool = false
    ) -> EquipmentIcon? {
        let found = icons(equipment: equipment, name: name, boxingDrill: boxingDrill)
        let loadOrder: [EquipmentIcon] = [
            .barbell, .ezBar, .dumbbell, .kettlebell, .cableMachine, .smithMachine,
            .machine, .pullUpBar, .squatRack, .band, .medicineBall,
            .plate, .trx, .boxing, .treadmill, .bike, .rower, .step, .bench, .mat,
        ]
        for icon in loadOrder where found.contains(icon) {
            return icon
        }
        return found.first
    }

    public static func icon(forEquipment raw: String) -> EquipmentIcon? {
        let text = normalize(raw)
        guard !text.isEmpty else { return nil }
        for rule in equipmentRules where rule.matches(text) {
            return rule.icon
        }
        return nil
    }

    public static func iconsFromName(_ raw: String) -> [EquipmentIcon] {
        let text = normalize(raw)
        guard !text.isEmpty else { return [] }
        var icons: [EquipmentIcon] = []
        for rule in nameRules where rule.matches(text) {
            append(rule.icon, to: &icons)
        }
        return icons
    }

    private static func shouldAddNameExtra(_ icon: EquipmentIcon, name: String, existing: [EquipmentIcon]) -> Bool {
        let text = normalize(name)
        switch icon {
        case .step:
            return text.contains("elevated") || text.contains("step") || text.contains("box jump") || text.contains("platform")
        case .bench:
            return text.contains("bench") || text.contains("bulgarian") || text.contains("incline") || text.contains("decline")
        case .dumbbell:
            return text.contains("dumbbell") || text.contains("bulgarian")
        default:
            return false
        }
    }

    private static func append(_ icon: EquipmentIcon, to icons: inout [EquipmentIcon]) {
        if !icons.contains(icon) {
            icons.append(icon)
        }
    }

    private static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
    }

    private struct Rule {
        let icon: EquipmentIcon
        let needles: [String]
        var unless: [String] = []

        func matches(_ text: String) -> Bool {
            if unless.contains(where: { text.contains($0) }) { return false }
            return needles.contains { text.contains($0) }
        }
    }

    /// Longer, more specific equipment names come first.
    private static let equipmentRules: [Rule] = [
        Rule(icon: .ezBar, needles: ["ez bar", "ezbar", "ez curl"]),
        Rule(icon: .smithMachine, needles: ["smith"]),
        Rule(icon: .cableMachine, needles: ["cable"]),
        Rule(icon: .squatRack, needles: ["squat rack", "power rack", "half rack"]),
        Rule(icon: .pullUpBar, needles: ["pull up bar", "pullup bar", "chin up bar"]),
        Rule(icon: .machine, needles: [
            "selectorized", "plate loaded", "leg press", "calf raise machine",
            "assisted pull", "machine",
        ]),
        Rule(icon: .kettlebell, needles: ["kettlebell", "kettle bell"]),
        Rule(icon: .dumbbell, needles: ["dumbbell", "dumbell"]),
        Rule(icon: .barbell, needles: ["barbell", "trap bar", "hex bar"]),
        Rule(icon: .bench, needles: ["bench"]),
        Rule(icon: .step, needles: ["step", "platform", "plyo box", "box"]),
        Rule(icon: .band, needles: ["band"]),
        Rule(icon: .medicineBall, needles: ["medicine ball", "med ball", "slam ball"]),
        Rule(icon: .plate, needles: ["plate", "weight plate"]),
        Rule(icon: .trx, needles: ["trx", "suspension"]),
        Rule(icon: .boxing, needles: ["boxing", "glove", "heavy bag", "punch"]),
        Rule(icon: .mat, needles: ["mat"]),
        Rule(icon: .treadmill, needles: ["treadmill"]),
        Rule(icon: .bike, needles: ["bike", "cycle", "assault bike"]),
        Rule(icon: .rower, needles: ["rower", "rowing machine", "erg"]),
    ]

    /// Name inference. Barbell rows stay barbell work, not a cardio rower.
    private static let nameRules: [Rule] = [
        Rule(icon: .ezBar, needles: ["ez bar", "ezbar"]),
        Rule(icon: .smithMachine, needles: ["smith"]),
        Rule(icon: .cableMachine, needles: ["cable", "pulldown", "pushdown"]),
        Rule(icon: .kettlebell, needles: ["kettlebell", "kettle bell"]),
        Rule(icon: .dumbbell, needles: ["dumbbell", "dumbell", "bulgarian", "arnold"]),
        Rule(icon: .barbell, needles: ["barbell"], unless: ["dumbbell"]),
        Rule(icon: .bench, needles: ["bench", "incline", "decline", "bulgarian", "hip thrust"]),
        Rule(icon: .step, needles: ["elevated", "step up", "stepup", "box jump", "platform"]),
        Rule(icon: .pullUpBar, needles: ["pull up", "pullup", "chin up", "chinup"], unless: ["assisted"]),
        Rule(icon: .squatRack, needles: ["squat rack"]),
        Rule(icon: .machine, needles: ["leg press", "pec fly machine", "machine"]),
        Rule(icon: .band, needles: ["band"]),
        Rule(icon: .medicineBall, needles: ["medicine ball", "med ball"]),
        Rule(icon: .plate, needles: ["plate pinch", "plate raise"]),
        Rule(icon: .trx, needles: ["trx", "suspension"]),
        Rule(icon: .boxing, needles: ["boxing"]),
        Rule(icon: .mat, needles: ["plank", "dead bug", "bird dog", "stretch"]),
        Rule(icon: .treadmill, needles: ["treadmill"]),
        Rule(icon: .bike, needles: ["bike", "cycling"]),
        Rule(icon: .rower, needles: ["rowing machine", "rower", "erg"], unless: ["barbell", "dumbbell", "cable"]),
    ]
}
