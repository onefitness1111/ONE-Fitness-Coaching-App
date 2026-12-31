import Foundation

public let lbsPerKg = 2.2046226218

public enum WorkoutRules {
    /// Classify a prescription. Boxing drills win, then timed, then distance.
    /// A loaded lift stays weighted even when the coach left the prescribed
    /// weight blank. The watch uses Coach Chris's weight-box rule, not the
    /// iPhone grid, which always shows weight.
    /// Only an unloaded rep movement is bodyweight.
    /// Loaded timed or distance movements keep that kind so the timer and
    /// distance stay on screen. The watch adds a weight box beside them.
    public static func logKind(_ exercise: ExercisePrescription) -> ExerciseLogKind {
        if exercise.boxingDrill || (exercise.rounds ?? 0) > 0 {
            return .boxing
        }
        if !(exercise.time ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .timed
        }
        if !(exercise.distance ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .distance
        }
        if isWeightedMovement(exercise) {
            return .strength
        }
        return .bodyweight
    }

    /// True when the watch should show a weight box.
    /// Library equipment, a load word in the name, or "weighted" wins.
    /// A missing prescribed weight does not make a loaded lift bodyweight.
    public static func isWeightedMovement(_ exercise: ExercisePrescription) -> Bool {
        WeightBoxRule.showsWeightBox(exercise)
    }

    /// Loaded timed or distance work still uses that log kind, and also
    /// needs a canonical pound value before the set counts as complete.
    public static func requiresWeight(_ exercise: ExercisePrescription) -> Bool {
        let kind = logKind(exercise)
        if kind == .boxing { return false }
        return isWeightedMovement(exercise)
    }

    /// Assisted chin-up and assisted pull-up log assistance in the weight field.
    public static func showsAssistBox(_ exercise: ExercisePrescription) -> Bool {
        WeightBoxRule.showsAssistBox(exercise)
    }

    public static func showsLoadInput(_ exercise: ExercisePrescription) -> Bool {
        requiresWeight(exercise) || showsAssistBox(exercise)
    }

    public static func setIsValidCompletion(
        kind: ExerciseLogKind,
        reps: Int?,
        weight: Double?,
        time: String?,
        distance: String?,
        roundsCompleted: Int? = nil,
        requiresWeight: Bool = false,
        requiresAssist: Bool = false
    ) -> Bool {
        let weightReady = !requiresWeight || (weight ?? 0) > 0
        let assistReady = !requiresAssist || (weight != nil && (weight ?? -1) >= 0)
        switch kind {
        case .strength:
            return (reps ?? 0) > 0 && (weight ?? 0) > 0
        case .bodyweight:
            return (reps ?? 0) > 0 && assistReady
        case .timed:
            return (hasPositiveMeasure(time) || (reps ?? 0) > 0) && weightReady
        case .distance:
            return (hasPositiveMeasure(distance) || (reps ?? 0) > 0) && weightReady
        case .boxing:
            return (roundsCompleted ?? 0) > 0 || (reps ?? 0) > 0
        }
    }

    /// Assist prescriptions may be zero. Other lifts still treat zero as blank.
    public static func parseAssistTarget(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression) else {
            return nil
        }
        let value = Double(trimmed[match])
        guard let value, value >= 0 else { return nil }
        return value
    }

    public static func hasPositiveMeasure(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(":") {
            return (parseRestSeconds(trimmed) ?? 0) > 0
        }
        guard let match = trimmed.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression) else {
            return false
        }
        let value = Double(trimmed[match])
        return (value ?? 0) > 0
    }

    /// Seconds of prescribed rest. Accepts `90`, `90s`, `2m`, `1:30`, `90 sec`.
    public static func parseRestSeconds(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.isEmpty { return nil }

        if let clock = text.range(of: #"^(\d+):(\d{1,2})$"#, options: .regularExpression) {
            let parts = text[clock].split(separator: ":")
            if parts.count == 2, let minutes = Int(parts[0]), let seconds = Int(parts[1]) {
                let total = minutes * 60 + seconds
                return total > 0 ? total : nil
            }
        }

        if text.range(of: #"^(\d+(?:\.\d+)?)\s*m(?:in(?:ute)?s?)?$"#, options: .regularExpression) != nil {
            let number = text.replacingOccurrences(of: #"[^0-9.]"#, with: "", options: .regularExpression)
            if let minutes = Double(number) {
                let total = Int((minutes * 60).rounded())
                return total > 0 ? total : nil
            }
        }

        if text.range(of: #"^(\d+)\s*s(?:ec(?:ond)?s?)?$"#, options: .regularExpression) != nil {
            let number = text.replacingOccurrences(of: #"[^0-9]"#, with: "", options: .regularExpression)
            if let seconds = Int(number), seconds > 0 { return seconds }
        }

        if let bare = Int(text), bare > 0 { return bare }
        return nil
    }

    public static func formatRestClock(_ seconds: Int) -> String {
        let safe = max(0, seconds)
        return "\(safe / 60):\(String(format: "%02d", safe % 60))"
    }

    public static func parseTargetWeight(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression) else {
            return nil
        }
        let value = Double(trimmed[match])
        guard let value, value > 0 else { return nil }
        return value
    }

    public static func workoutSupersetId(_ exercise: ExercisePrescription) -> String? {
        let id = exercise.supersetId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return id.isEmpty ? nil : id
    }

    /// Consecutive exercises that share a non-empty superset id.
    public static func groupWorkoutSteps(_ exercises: [ExercisePrescription]) -> [(start: Int, end: Int)] {
        var steps: [(Int, Int)] = []
        var i = 0
        while i < exercises.count {
            let id = workoutSupersetId(exercises[i])
            if id == nil {
                steps.append((i, i))
                i += 1
                continue
            }
            var j = i + 1
            while j < exercises.count && workoutSupersetId(exercises[j]) == id {
                j += 1
            }
            if j - i >= 2 {
                steps.append((i, j - 1))
            } else {
                steps.append((i, i))
            }
            i = j
        }
        return steps
    }

    public static func supersetPosition(
        exercises: [ExercisePrescription],
        index: Int
    ) -> (letter: String, count: Int, partnerIndex: Int?)? {
        let steps = groupWorkoutSteps(exercises)
        for step in steps where index >= step.start && index <= step.end && step.end > step.start {
            let offset = index - step.start
            let letter = String(UnicodeScalar(65 + offset)!)
            let partner: Int
            if index < step.end {
                partner = index + 1
            } else {
                partner = step.start
            }
            return (letter, step.end - step.start + 1, partner)
        }
        return nil
    }

    public static func loadKind(equipment: [String], name: String, laterality: String) -> LoadKind {
        if isDumbbellLoad(equipment: equipment, name: name) {
            if isSingleDumbbellLoad(name: name, laterality: laterality) {
                return .singleDumbbell
            }
            return .bilateralDumbbell
        }
        if isEzBarLoad(equipment: equipment, name: name) { return .ezBar }
        if isBarbellLoad(equipment: equipment, name: name) { return .barbell }
        return .other
    }

    public static func kgToLbs(_ kg: Double) -> Double { kg * lbsPerKg }
    public static func lbsToKg(_ lbs: Double) -> Double { lbs / lbsPerKg }

    public static func formatLoggedWeight(_ n: Double, unit: WeightUnit = .lbs) -> String {
        if unit == .kg {
            let rounded = (n * 10).rounded() / 10
            if abs(rounded - rounded.rounded()) < 0.001 {
                return String(Int(rounded.rounded()))
            }
            return String(format: "%.1f", rounded)
        }
        if abs(n - n.rounded()) < 0.001 { return String(Int(n.rounded())) }
        let one = (n * 10).rounded() / 10
        if abs(one - one.rounded()) < 0.001 { return String(Int(one.rounded())) }
        if abs(n - one) < 0.001 { return String(format: "%.1f", one) }
        return String(n)
    }

    /// Canonical stored pounds, shown in the user's lb/kg unit.
    /// Loading-method settings never change a displayed or already-saved weight.
    public static func displayLoggedWeight(totalLbs: Double, unit: WeightUnit = .lbs) -> String {
        if unit == .kg {
            return formatLoggedWeight(lbsToKg(totalLbs), unit: .kg)
        }
        return formatLoggedWeight(totalLbs, unit: .lbs)
    }

    public static func displayUnitLabel(unit: WeightUnit = .lbs) -> String {
        unit == .kg ? "kg" : "lbs"
    }

    /// Crown step for a newly typed entry. Saved values stay unchanged until
    /// the client actually turns the Crown.
    public static func crownStep(field: String, prefs: WeightLoggingPrefs, kind: LoadKind, entered: Double) -> Double {
        if field != "weight" { return 1 }
        if prefs.unit == .kg { return 2.5 }
        if kind.isDumbbell, entered <= 20 { return 2.5 }
        return 5
    }

    public static func crownRange(field: String, prefs: WeightLoggingPrefs) -> ClosedRange<Double> {
        switch field {
        case "reps":
            return 0...100
        case "weight":
            return prefs.unit == .kg ? 0...500 : 0...1100
        case "time":
            return 0...3600
        case "distance":
            return 0...50000
        default:
            return 0...100
        }
    }

    /// Turns the number in the box into canonical total pounds.
    public static func enteredToCanonicalLbs(
        entered: Double,
        prefs: WeightLoggingPrefs,
        kind: LoadKind
    ) -> Double {
        var lbs = prefs.unit == .kg ? kgToLbs(entered) : entered
        if kind.isBarLoad && prefs.barbell == .addedToBar {
            lbs += emptyBarWeightLb(prefs, kind)
        }
        if kind == .bilateralDumbbell && prefs.dumbbell == .perDumbbell {
            lbs *= 2
        }
        return lbs
    }

    public static func canonicalLbsToEntered(
        totalLbs: Double,
        prefs: WeightLoggingPrefs,
        kind: LoadKind
    ) -> Double {
        var lbs = totalLbs
        if kind.isBarLoad && prefs.barbell == .addedToBar {
            lbs = max(0, lbs - emptyBarWeightLb(prefs, kind))
        }
        if kind == .bilateralDumbbell && prefs.dumbbell == .perDumbbell {
            lbs /= 2
        }
        return prefs.unit == .kg ? lbsToKg(lbs) : lbs
    }

    public static func emptyBarWeightLb(_ prefs: WeightLoggingPrefs, _ kind: LoadKind) -> Double {
        if kind == .ezBar { return prefs.ezBarWeightLb }
        if kind == .barbell { return prefs.barWeightLb }
        return 0
    }

    public static func weightInputLabel(prefs: WeightLoggingPrefs, kind: LoadKind) -> String {
        let unit = prefs.unitLabel
        if kind.isBarLoad && prefs.barbell == .addedToBar {
            return "Add (\(unit))"
        }
        if kind == .bilateralDumbbell && prefs.dumbbell == .perDumbbell {
            return "Each (\(unit))"
        }
        return unit
    }

    /// Newest timestamp wins. An explicit clear is kept when it is newer.
    public static func mergeLiveField(_ current: LiveFieldStamp, _ incoming: LiveFieldStamp) -> LiveFieldStamp {
        guard let incomingAt = incoming.at else { return current }
        if current.at == nil || incomingAt > current.at! {
            return incoming
        }
        return current
    }

    public static func fieldKey(_ op: OutboxOp) -> String {
        [op.clientId, op.date, op.dayId, op.programId, op.exerciseId, String(op.setNum), op.field, op.attemptId].joined(separator: "|")
    }

    public static func queueLiveLogOp(_ waiting: [OutboxOp], _ op: OutboxOp, issued: inout Int, highWater: inout [String: Int]) -> [OutboxOp] {
        var next = waiting
        var queued = op
        if op.kind == "set" {
            let key = fieldKey(op)
            let previous = next.first(where: { fieldKey($0) == key })
            let seen = max(highWater[key] ?? 0, previous?.revision ?? 0)
            // A persist of the same pending edit keeps its identity.
            // A newer edit gets a new id and a revision that cannot restart
            // after the previous operation was acknowledged or quarantined.
            if let previous, previous.opId == op.opId, previous.revision == op.revision, previous.value == op.value, previous.text == op.text {
                queued = previous
            } else if !op.opId.isEmpty, op.revision > seen {
                queued = op
                issued = max(issued, op.revision)
                highWater[key] = op.revision
            } else if !op.opId.isEmpty, previous == nil, op.revision > 0, op.revision >= (highWater[key] ?? 0) {
                // Re-persist of the same pending edit keeps its identity.
                // A stale acknowledged revision is dropped by the engine before persist.
                queued = op
                issued = max(issued, op.revision)
                highWater[key] = max(highWater[key] ?? 0, op.revision)
            } else {
                issued += 1
                queued.opId = UUID().uuidString
                queued.revision = max(seen + 1, issued)
                issued = queued.revision
                highWater[key] = queued.revision
            }
            next.removeAll { fieldKey($0) == key }
        } else if queued.opId.isEmpty {
            queued.opId = UUID().uuidString
        }
        next.append(queued)
        return next
    }

    public static func queueLiveLogOp(_ waiting: [OutboxOp], _ op: OutboxOp) -> [OutboxOp] {
        var issued = waiting.map(\.revision).max() ?? 0
        var highWater: [String: Int] = [:]
        for item in waiting where item.kind == "set" {
            let key = fieldKey(item)
            highWater[key] = max(highWater[key] ?? 0, item.revision)
        }
        return queueLiveLogOp(waiting, op, issued: &issued, highWater: &highWater)
    }

    public static func sameOperation(_ lhs: OutboxOp, _ rhs: OutboxOp) -> Bool {
        lhs.opId == rhs.opId && lhs.revision == rhs.revision
    }

    /// Phone `getLastSetData`: exact exercise name, same day id, newest log first.
    /// A different day does not borrow this value. Name match is case-sensitive,
    /// matching the iPhone logger.
    public static func lastSetOnDay(
        logs: [WorkoutLogEntry],
        exerciseName: String,
        setNum: Int,
        dayId: String?
    ) -> LastPerformance? {
        // Phone stores logs oldest first and reverses them. Sort newest first
        // so a newest-first export still yields the same latest completed set.
        var ordered = logs.sorted { a, b in
            let left = a.loggedAt ?? a.date
            let right = b.loggedAt ?? b.date
            if left != right { return left > right }
            return a.date > b.date
        }
        if let dayId {
            ordered = ordered.filter { $0.dayId == dayId }
        }
        for log in ordered {
            guard let exercise = log.exercises.first(where: { $0.name == exerciseName }) else { continue }
            guard let set = exercise.sets.first(where: { $0.setNum == setNum && $0.completed }) else { continue }
            return LastPerformance(
                reps: set.completedReps,
                weight: set.completedWeight,
                time: set.completedTime,
                distance: set.completedDistance
            )
        }
        return nil
    }

    /// Shared phone and watch recall.
    /// Same day id and exact exercise name win first. A missing field then
    /// falls back to the newest completed value for the same exercise on any
    /// program or day: library id first, then exact name. Null fields are
    /// skipped independently.
    public static func previousPerformance(
        logs: [WorkoutLogEntry],
        exercise: ExercisePrescription,
        setNum: Int,
        dayId: String?
    ) -> LastPerformance? {
        var reps: Int?
        var weight: Double?
        var time: String?
        var distance: String?

        func take(_ set: LoggedSet) {
            if reps == nil { reps = set.completedReps }
            if weight == nil { weight = set.completedWeight }
            if time == nil, hasPositiveMeasure(set.completedTime) { time = set.completedTime }
            if distance == nil, hasPositiveMeasure(set.completedDistance) { distance = set.completedDistance }
        }

        func filled() -> Bool {
            reps != nil && weight != nil && time != nil && distance != nil
        }

        let ordered = newestLogs(logs)
        if let dayId {
            for log in ordered where log.dayId == dayId {
                guard let logged = log.exercises.first(where: { $0.name == exercise.name }) else { continue }
                guard let set = logged.sets.first(where: { $0.setNum == setNum && $0.completed }) else { continue }
                take(set)
            }
        }

        if !filled() {
            let id = exercise.exerciseId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !id.isEmpty {
                for log in ordered {
                    guard let logged = log.exercises.first(where: {
                        ($0.exerciseId ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == id
                    }) else { continue }
                    guard let set = logged.sets.first(where: { $0.setNum == setNum && $0.completed }) else { continue }
                    take(set)
                }
            }
            for log in ordered {
                guard let logged = log.exercises.first(where: { $0.name == exercise.name }) else { continue }
                guard let set = logged.sets.first(where: { $0.setNum == setNum && $0.completed }) else { continue }
                take(set)
            }
        }

        if reps == nil || weight == nil || time == nil || distance == nil {
            takeClosestEarlier(ordered: ordered, exercise: exercise, setNum: setNum, dayId: dayId, take: take)
        }

        if reps == nil && weight == nil && time == nil && distance == nil { return nil }
        return LastPerformance(reps: reps, weight: weight, time: time, distance: distance)
    }

    /// When this set number was never completed, use the closest earlier completed set.
    private static func takeClosestEarlier(
        ordered: [WorkoutLogEntry],
        exercise: ExercisePrescription,
        setNum: Int,
        dayId: String?,
        take: (LoggedSet) -> Void
    ) {
        func closest(_ logged: LoggedExercise) -> LoggedSet? {
            logged.sets
                .filter { $0.completed && $0.setNum < setNum }
                .max { $0.setNum < $1.setNum }
        }
        if let dayId {
            for log in ordered where log.dayId == dayId {
                guard let logged = log.exercises.first(where: { $0.name == exercise.name }) else { continue }
                if let set = closest(logged) { take(set); return }
            }
        }
        let id = exercise.exerciseId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !id.isEmpty {
            for log in ordered {
                guard let logged = log.exercises.first(where: {
                    ($0.exerciseId ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == id
                }) else { continue }
                if let set = closest(logged) { take(set); return }
            }
        }
        for log in ordered {
            guard let logged = log.exercises.first(where: { $0.name == exercise.name }) else { continue }
            if let set = closest(logged) { take(set); return }
        }
    }

    private static func newestLogs(_ logs: [WorkoutLogEntry]) -> [WorkoutLogEntry] {
        logs.sorted { a, b in
            let left = a.loggedAt ?? a.date
            let right = b.loggedAt ?? b.date
            if left != right { return left > right }
            return a.date > b.date
        }
    }

    /// Last completed performance of this exercise and set, newest log first.
    /// Library id wins when both sides have one. Otherwise the same name,
    /// ignoring capitals and extra spaces. Searches every program and day.
    public static func lastTimeFor(
        logs: [WorkoutLogEntry],
        exerciseName: String,
        setNum: Int,
        exerciseId: String?
    ) -> LastPerformance? {
        let name = exerciseName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let id = exerciseId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty && id.isEmpty { return nil }
        let sorted = logs.sorted { a, b in
            if a.date != b.date { return a.date > b.date }
            return (a.loggedAt ?? "") > (b.loggedAt ?? "")
        }
        for log in sorted {
            guard let exercise = loggedExercise(log.exercises, name: name, id: id) else { continue }
            guard let set = exercise.sets.first(where: { $0.setNum == setNum && $0.completed }) else { continue }
            if set.completedReps == nil && (set.completedWeight == nil || set.completedWeight == 0)
                && !hasPositiveMeasure(set.completedTime) && !hasPositiveMeasure(set.completedDistance) {
                continue
            }
            return LastPerformance(
                reps: set.completedReps,
                weight: set.completedWeight,
                time: set.completedTime,
                distance: set.completedDistance
            )
        }
        return nil
    }

    public static func firstUnfinishedExerciseIndex(
        exercises: [ExercisePrescription],
        logged: [String: [Int: LoggedSet]]
    ) -> Int {
        for (index, exercise) in exercises.enumerated() {
            if nextUnfinishedSet(exercise: exercise, logged: logged[exercise.id] ?? [:]) != nil {
                return index
            }
        }
        return max(0, exercises.count - 1)
    }

    public static func nextUnfinishedSet(
        exercise: ExercisePrescription,
        logged: [Int: LoggedSet]
    ) -> Int? {
        let count = exercise.prescribedSets
        for setNum in 1...count {
            if logged[setNum]?.completed != true {
                return setNum
            }
        }
        return nil
    }

    public static func workoutLogHasCompletedWork(_ entry: WorkoutLogEntry) -> Bool {
        for exercise in entry.exercises {
            if (exercise.roundsCompleted ?? 0) > 0 { return true }
            for set in exercise.sets where set.completed {
                if (set.completedReps ?? 0) > 0 || (set.completedWeight ?? 0) > 0 { return true }
                if !(set.completedTime ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
                if !(set.completedDistance ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            }
        }
        return false
    }

    public static func ymd(_ date: Date = Date(), calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func loggedExercise(_ exercises: [LoggedExercise], name: String, id: String) -> LoggedExercise? {
        if !id.isEmpty {
            if let match = exercises.first(where: { ($0.exerciseId ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == id }) {
                return match
            }
        }
        if name.isEmpty { return nil }
        return exercises.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name }
    }

    private static func nameHas(_ name: String, _ word: String) -> Bool {
        name.lowercased().contains(word)
    }

    private static func isDumbbellLoad(equipment: [String], name: String) -> Bool {
        if equipment.map({ $0.lowercased() }).contains(where: { $0.contains("dumbbell") }) { return true }
        return nameHas(name, "dumbbell") || nameHas(name, "dumbell")
    }

    private static func normalizeLoadText(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "-", with: " ")
    }

    private static func textIndicatesEzBar(_ text: String) -> Bool {
        let n = normalizeLoadText(text)
        if n == "ez" || n == "ez curl" { return true }
        return n.contains("ez bar") || n.contains("ezbar") || n.contains("ez curl bar") || n.contains("ez curl")
    }

    private static func isEzBarLoad(equipment: [String], name: String) -> Bool {
        if isDumbbellLoad(equipment: equipment, name: name) { return false }
        if equipment.contains(where: textIndicatesEzBar) { return true }
        return textIndicatesEzBar(name)
    }

    private static func textIndicatesBarbell(_ text: String) -> Bool {
        let n = normalizeLoadText(text)
        return n.contains("barbell")
            || textIndicatesEzBar(text)
            || n.contains("trap bar")
            || n.contains("trapbar")
            || n.contains("hex bar")
            || n.contains("hexbar")
            || n.contains("landmine")
    }

    private static func isBarbellLoad(equipment: [String], name: String) -> Bool {
        if isDumbbellLoad(equipment: equipment, name: name) { return false }
        if equipment.contains(where: textIndicatesBarbell) { return true }
        return textIndicatesBarbell(name)
    }

    private static func isSingleDumbbellLoad(name: String, laterality: String) -> Bool {
        if laterality.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "unilateral" {
            return true
        }
        let n = normalizeLoadText(name)
        let hints = [
            "goblet", "single arm", "one arm", "single db", "single dumbbell",
            "single dumbell", "1 db", "1 dumbbell", "bulgarian",
        ]
        return hints.contains { n.contains($0) }
    }
}
