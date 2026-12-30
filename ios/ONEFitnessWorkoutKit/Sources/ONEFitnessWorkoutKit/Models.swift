import Foundation

/// How a prescribed movement is finished. Mirrors `ExerciseLogKind` on iPhone.
public enum ExerciseLogKind: String, Codable, Sendable {
    case strength
    case bodyweight
    case timed
    case distance
    case boxing
}

public enum LoadKind: String, Codable, Sendable {
    case barbell
    case ezBar
    case bilateralDumbbell
    case singleDumbbell
    case other

    public var isBarLoad: Bool { self == .barbell || self == .ezBar }
    public var isDumbbell: Bool { self == .bilateralDumbbell || self == .singleDumbbell }
}

public enum WeightUnit: String, Codable, Sendable {
    case lbs
    case kg
}

public enum BarbellLogMode: String, Codable, Sendable {
    case addedToBar
    case totalIncludingBar
}

public enum DumbbellLogMode: String, Codable, Sendable {
    case perDumbbell
    case totalWeight
}

public enum Side: String, Codable, Sendable {
    case first
    case other
}

public enum SyncStatus: String, Codable, Sendable {
    case savedLocally
    case pendingSync
    case synced
    case actionRequired
    case heldChanges
}

public enum WorkoutPhase: String, Codable, Sendable {
    case idle
    case active
    case paused
    case finishing
    case summary
}

/// Local weight-logging choices. Canonical storage stays total pounds.
public struct WeightLoggingPrefs: Codable, Equatable, Sendable {
    public var unit: WeightUnit
    public var barbell: BarbellLogMode
    public var dumbbell: DumbbellLogMode
    public var barWeightLb: Double
    public var ezBarWeightLb: Double

    public init(
        unit: WeightUnit = .lbs,
        barbell: BarbellLogMode = .totalIncludingBar,
        dumbbell: DumbbellLogMode = .totalWeight,
        barWeightLb: Double = 45,
        ezBarWeightLb: Double = 20
    ) {
        self.unit = unit
        self.barbell = barbell
        self.dumbbell = dumbbell
        self.barWeightLb = barWeightLb
        self.ezBarWeightLb = ezBarWeightLb
    }

    public var unitLabel: String { unit == .kg ? "kg" : "lbs" }
}

public struct ExercisePrescription: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var exerciseId: String?
    public var sets: Int
    public var reps: Int
    public var weight: String?
    public var time: String?
    public var distance: String?
    public var rest: String?
    public var laterality: String
    public var supersetId: String?
    public var rounds: Int?
    public var boxingDrill: Bool
    public var equipment: [String]
    public var swappedIn: Bool

    public init(
        id: String,
        name: String,
        exerciseId: String? = nil,
        sets: Int = 3,
        reps: Int = 0,
        weight: String? = nil,
        time: String? = nil,
        distance: String? = nil,
        rest: String? = nil,
        laterality: String = "bilateral",
        supersetId: String? = nil,
        rounds: Int? = nil,
        boxingDrill: Bool = false,
        equipment: [String] = [],
        swappedIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.exerciseId = exerciseId
        self.sets = sets
        self.reps = reps
        self.weight = weight
        self.time = time
        self.distance = distance
        self.rest = rest
        self.laterality = laterality
        self.supersetId = supersetId
        self.rounds = rounds
        self.boxingDrill = boxingDrill
        self.equipment = equipment
        self.swappedIn = swappedIn
    }

    public var isUnilateral: Bool {
        laterality.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "unilateral"
    }

    public var prescribedSets: Int { sets > 0 ? sets : 3 }
}

/// Day-level boxing clock. Mirrors the iPhone `boxing` object:
/// total rounds, round length, and the break between rounds.
public struct BoxingDayClock: Codable, Equatable, Sendable {
    public var totalRounds: Int
    public var roundSeconds: Int
    public var breakSeconds: Int

    public init(totalRounds: Int, roundSeconds: Int, breakSeconds: Int) {
        self.totalRounds = totalRounds
        self.roundSeconds = roundSeconds
        self.breakSeconds = breakSeconds
    }

    public static func parse(_ raw: Any?) -> BoxingDayClock? {
        guard let dict = raw as? [String: Any] else { return nil }
        let rounds = intValue(dict["totalRounds"])
        let work = intValue(dict["roundSeconds"])
        let rest = intValue(dict["breakSeconds"])
        guard let rounds, let work, let rest, rounds >= 1, work >= 1, rest >= 0 else { return nil }
        return BoxingDayClock(totalRounds: rounds, roundSeconds: work, breakSeconds: rest)
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let value = raw as? String { return Int(value) }
        return nil
    }
}

public struct ProgramDay: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var exercises: [ExercisePrescription]
    public var suggested: Bool
    public var boxing: BoxingDayClock?
    public var startHere: Bool
    public var countsTowardFive: Bool

    public init(
        id: String,
        title: String,
        exercises: [ExercisePrescription],
        suggested: Bool = false,
        boxing: BoxingDayClock? = nil,
        startHere: Bool = false,
        countsTowardFive: Bool = true
    ) {
        self.id = id
        self.title = title
        self.exercises = exercises
        self.suggested = suggested
        self.boxing = boxing
        self.startHere = startHere
        self.countsTowardFive = countsTowardFive
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        exercises = try c.decode([ExercisePrescription].self, forKey: .exercises)
        suggested = try c.decodeIfPresent(Bool.self, forKey: .suggested) ?? false
        boxing = try c.decodeIfPresent(BoxingDayClock.self, forKey: .boxing)
        startHere = try c.decodeIfPresent(Bool.self, forKey: .startHere) ?? false
        countsTowardFive = try c.decodeIfPresent(Bool.self, forKey: .countsTowardFive) ?? true
    }
}

public struct SavedProgram: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var status: String
    public var programDays: [ProgramDay]

    public init(id: String, name: String, status: String = "active", programDays: [ProgramDay]) {
        self.id = id
        self.name = name
        self.status = status
        self.programDays = programDays
    }
}

public struct LoggedSet: Codable, Equatable, Sendable {
    public var setNum: Int
    public var targetReps: Int
    public var completedReps: Int?
    public var completedWeight: Double?
    public var completedTime: String?
    public var completedDistance: String?
    public var completed: Bool
    public var firstSideReps: Int?
    public var otherSideReps: Int?
    public var firstSideWeight: Double?
    public var otherSideWeight: Double?
    public var firstSideTime: String?
    public var otherSideTime: String?
    public var setLoggedAt: String?
    public var repsAt: String?
    public var weightAt: String?
    public var timeAt: String?
    public var distanceAt: String?
    public var clearedFields: [String]

    public init(
        setNum: Int,
        targetReps: Int = 0,
        completedReps: Int? = nil,
        completedWeight: Double? = nil,
        completedTime: String? = nil,
        completedDistance: String? = nil,
        completed: Bool = false,
        firstSideReps: Int? = nil,
        otherSideReps: Int? = nil,
        firstSideWeight: Double? = nil,
        otherSideWeight: Double? = nil,
        firstSideTime: String? = nil,
        otherSideTime: String? = nil,
        setLoggedAt: String? = nil,
        repsAt: String? = nil,
        weightAt: String? = nil,
        timeAt: String? = nil,
        distanceAt: String? = nil,
        clearedFields: [String] = []
    ) {
        self.setNum = setNum
        self.targetReps = targetReps
        self.completedReps = completedReps
        self.completedWeight = completedWeight
        self.completedTime = completedTime
        self.completedDistance = completedDistance
        self.completed = completed
        self.firstSideReps = firstSideReps
        self.otherSideReps = otherSideReps
        self.firstSideWeight = firstSideWeight
        self.otherSideWeight = otherSideWeight
        self.firstSideTime = firstSideTime
        self.otherSideTime = otherSideTime
        self.setLoggedAt = setLoggedAt
        self.repsAt = repsAt
        self.weightAt = weightAt
        self.timeAt = timeAt
        self.distanceAt = distanceAt
        self.clearedFields = clearedFields
    }
}

public struct LoggedExercise: Codable, Equatable, Sendable {
    public var name: String
    public var exerciseId: String?
    public var sets: [LoggedSet]
    public var roundsPlanned: Int?
    public var roundsCompleted: Int?

    public init(
        name: String,
        exerciseId: String? = nil,
        sets: [LoggedSet] = [],
        roundsPlanned: Int? = nil,
        roundsCompleted: Int? = nil
    ) {
        self.name = name
        self.exerciseId = exerciseId
        self.sets = sets
        self.roundsPlanned = roundsPlanned
        self.roundsCompleted = roundsCompleted
    }
}

public struct WorkoutLogEntry: Codable, Equatable, Sendable {
    public var id: String
    public var date: String
    public var programId: String
    public var programName: String
    public var dayId: String
    public var dayTitle: String
    public var exercises: [LoggedExercise]
    public var loggedAt: String?
    public var loggedBy: String
    public var durationMin: Int?
    public var incomplete: Bool
    public var averageHeartRate: Int?
    public var estimatedCalories: Int?
    /// Local finish revision. An older upload acknowledgement cannot drop a newer edit.
    public var revision: Int

    public init(
        id: String,
        date: String,
        programId: String,
        programName: String,
        dayId: String,
        dayTitle: String,
        exercises: [LoggedExercise],
        loggedAt: String? = nil,
        loggedBy: String = "client",
        durationMin: Int? = nil,
        incomplete: Bool = false,
        averageHeartRate: Int? = nil,
        estimatedCalories: Int? = nil,
        revision: Int = 1
    ) {
        self.id = id
        self.date = date
        self.programId = programId
        self.programName = programName
        self.dayId = dayId
        self.dayTitle = dayTitle
        self.exercises = exercises
        self.loggedAt = loggedAt
        self.loggedBy = loggedBy
        self.durationMin = durationMin
        self.incomplete = incomplete
        self.averageHeartRate = averageHeartRate
        self.estimatedCalories = estimatedCalories
        self.revision = revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        date = try c.decode(String.self, forKey: .date)
        programId = try c.decode(String.self, forKey: .programId)
        programName = try c.decode(String.self, forKey: .programName)
        dayId = try c.decode(String.self, forKey: .dayId)
        dayTitle = try c.decode(String.self, forKey: .dayTitle)
        exercises = try c.decode([LoggedExercise].self, forKey: .exercises)
        loggedAt = try c.decodeIfPresent(String.self, forKey: .loggedAt)
        loggedBy = try c.decodeIfPresent(String.self, forKey: .loggedBy) ?? "client"
        durationMin = try c.decodeIfPresent(Int.self, forKey: .durationMin)
        incomplete = try c.decodeIfPresent(Bool.self, forKey: .incomplete) ?? false
        averageHeartRate = try c.decodeIfPresent(Int.self, forKey: .averageHeartRate)
        estimatedCalories = try c.decodeIfPresent(Int.self, forKey: .estimatedCalories)
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
    }
}

public struct WorkoutAttempt: Codable, Equatable, Sendable {
    public var id: String
    public var clientId: String
    public var programId: String
    public var dayId: String
    public var sessionId: String
    public var startedAt: Date

    public init(
        id: String,
        clientId: String,
        programId: String,
        dayId: String,
        sessionId: String = "",
        startedAt: Date = Date()
    ) {
        self.id = id
        self.clientId = clientId
        self.programId = programId
        self.dayId = dayId
        self.sessionId = sessionId
        self.startedAt = startedAt
    }
}

/// Draft values on the current set. Placeholders are not logged until Log Set.
public struct SetDraft: Codable, Equatable, Sendable {
    public var reps: Int?
    public var weightLbs: Double?
    public var time: String?
    public var distance: String?
    public var confirmed: Bool

    public init(
        reps: Int? = nil,
        weightLbs: Double? = nil,
        time: String? = nil,
        distance: String? = nil,
        confirmed: Bool = false
    ) {
        self.reps = reps
        self.weightLbs = weightLbs
        self.time = time
        self.distance = distance
        self.confirmed = confirmed
    }
}

public struct LiveFieldStamp: Codable, Equatable, Sendable {
    public var value: Double?
    public var at: Date?
    public var cleared: Bool

    public init(value: Double? = nil, at: Date? = nil, cleared: Bool = false) {
        self.value = value
        self.at = at
        self.cleared = cleared
    }
}

public struct OutboxOp: Codable, Equatable, Sendable {
    public var kind: String
    public var clientId: String
    public var date: String
    public var dayId: String
    public var programId: String
    public var exerciseId: String
    public var setNum: Int
    public var field: String
    public var value: Double?
    public var at: Date
    public var attemptId: String
    public var text: String?
    public var opId: String
    public var revision: Int

    public init(
        kind: String = "set",
        clientId: String,
        date: String,
        dayId: String,
        programId: String,
        exerciseId: String,
        setNum: Int,
        field: String,
        value: Double?,
        at: Date,
        attemptId: String,
        text: String? = nil,
        opId: String = UUID().uuidString,
        revision: Int = 1
    ) {
        self.kind = kind
        self.clientId = clientId
        self.date = date
        self.dayId = dayId
        self.programId = programId
        self.exerciseId = exerciseId
        self.setNum = setNum
        self.field = field
        self.value = value
        self.at = at
        self.attemptId = attemptId
        self.text = text
        self.opId = opId
        self.revision = revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "set"
        clientId = try c.decode(String.self, forKey: .clientId)
        date = try c.decode(String.self, forKey: .date)
        dayId = try c.decode(String.self, forKey: .dayId)
        programId = try c.decode(String.self, forKey: .programId)
        exerciseId = try c.decode(String.self, forKey: .exerciseId)
        setNum = try c.decode(Int.self, forKey: .setNum)
        field = try c.decode(String.self, forKey: .field)
        value = try c.decodeIfPresent(Double.self, forKey: .value)
        at = try c.decode(Date.self, forKey: .at)
        attemptId = try c.decode(String.self, forKey: .attemptId)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        opId = try c.decodeIfPresent(String.self, forKey: .opId) ?? UUID().uuidString
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
    }
}

public struct LastPerformance: Equatable, Sendable {
    public var reps: Int?
    public var weight: Double?
    public var time: String?
    public var distance: String?

    public init(reps: Int? = nil, weight: Double? = nil, time: String? = nil, distance: String? = nil) {
        self.reps = reps
        self.weight = weight
        self.time = time
        self.distance = distance
    }
}

public struct WorkoutSummaryStats: Equatable, Sendable {
    public var setsCompleted: Int
    public var setsPrescribed: Int
    public var durationSeconds: Int
    public var averageHeartRate: Int?
    public var estimatedCalories: Int?
    public var incomplete: Bool

    public init(
        setsCompleted: Int,
        setsPrescribed: Int,
        durationSeconds: Int,
        averageHeartRate: Int? = nil,
        estimatedCalories: Int? = nil,
        incomplete: Bool
    ) {
        self.setsCompleted = setsCompleted
        self.setsPrescribed = setsPrescribed
        self.durationSeconds = durationSeconds
        self.averageHeartRate = averageHeartRate
        self.estimatedCalories = estimatedCalories
        self.incomplete = incomplete
    }
}
