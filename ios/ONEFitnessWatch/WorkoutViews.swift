import SwiftUI
import UIKit

/// Reps and weight digits only. Same font, size, and layout as the previous Text.
/// The gradient, edge highlight, and short shadow stay inside the glyph so the
/// column frame does not move.
private struct IlluminatedNumeral: View {
    enum Tone {
        case ghost, white, green
    }

    let text: String
    let size: CGFloat
    let tone: Tone

    var body: some View {
        ZStack {
            digit
                .foregroundStyle(fill)
            digit
                .foregroundStyle(highlight)
                .mask(edgeMask)
                .offset(y: -0.4)
                .accessibilityHidden(true)
        }
        .shadow(color: glow, radius: tone == .ghost ? 0.4 : 1.1, y: 0)
        .shadow(color: Color.black.opacity(tone == .ghost ? 0.08 : 0.28), radius: 0.4, y: 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private var digit: some View {
        Text(text)
            .font(.system(size: size, weight: .bold))
            .monospacedDigit()
            .tracking(-1.4)
            .minimumScaleFactor(0.45)
            .lineLimit(1)
    }

    private var fill: LinearGradient {
        LinearGradient(colors: fillColors, startPoint: .top, endPoint: .bottom)
    }

    private var fillColors: [Color] {
        switch tone {
        case .ghost:
            return [
                Color.white.opacity(0.36),
                Color.white.opacity(0.32),
                Color.white.opacity(0.28)
            ]
        case .white:
            return [
                Color.white,
                Color(white: 0.90),
                Color(white: 0.78)
            ]
        case .green:
            return [
                Color(red: 112 / 255, green: 220 / 255, blue: 150 / 255),
                Color(red: 78 / 255, green: 201 / 255, blue: 122 / 255),
                Color(red: 52 / 255, green: 156 / 255, blue: 94 / 255)
            ]
        }
    }

    private var highlight: Color {
        switch tone {
        case .ghost: return Color.white.opacity(0.08)
        case .white: return Color.white.opacity(0.55)
        case .green: return Color(red: 168 / 255, green: 236 / 255, blue: 190 / 255).opacity(0.45)
        }
    }

    private var glow: Color {
        switch tone {
        case .ghost: return Color.white.opacity(0.05)
        case .white: return Color.white.opacity(0.22)
        case .green: return Color(red: 78 / 255, green: 201 / 255, blue: 122 / 255).opacity(0.28)
        }
    }

    private var edgeMask: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .white, location: 0),
                .init(color: .white.opacity(0.35), location: 0.22),
                .init(color: .clear, location: 0.48)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

struct WorkoutPager: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        TabView(selection: Binding(
            get: { store.showMetrics ? 1 : 0 },
            set: { store.showMetrics = $0 == 1 }
        )) {
            ExerciseView().tag(0)
            MetricsView().tag(1)
        }
        .tabViewStyle(.verticalPage)
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(edges: .bottom)
    }
}

struct ExerciseView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        let engine = store.engine
        if engine.showsRestScreen {
            RestScreen()
        } else {
            workoutBody(engine: engine)
        }
    }

    private func workoutBody(engine: SessionEngine) -> some View {
        let exercise = engine.displayedExercise
        return GeometryReader { geo in
            let gap = WatchScale.gap(in: geo.size)
            let timed = exercise.map(WorkoutRules.logKind) == .timed
            let logHeight = WatchScale.primaryHeight * 0.6
            let numeral = timed
                ? min(36, max(24, geo.size.height * 0.14))
                : min(56, max(34, geo.size.height * 0.20))
            // Full-screen page reports the status-row inset. A page still
            // inside the safe area reports 0, and must not add that inset again.
            let topPad = max(40, geo.size.height * 0.185)
            let bottomPad = max(geo.safeAreaInsets.bottom, 4)
            let titleWidth = geo.size.width - WatchScale.sidePad(in: geo.size) * 2
            let titleLines = ExerciseTitleSplit.lines(
                name: displayTitle(engine: engine, exercise: exercise),
                equipment: exercise?.equipment ?? [],
                fitsOneLine: titleFits(displayTitle(engine: engine, exercise: exercise), width: titleWidth)
            )
            // A two-line title makes the header taller, so the value block
            // needs a smaller upward shift to keep the two gaps equal.
            let valueShift = (titleLines.second == nil ? -7 : 2) * geo.size.height / 215
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    VStack(spacing: 0) {
                        infoBlock(
                            engine: engine,
                            exercise: exercise,
                            titleWidth: titleWidth
                        )
                        if engine.displayedExercise.map(WorkoutRules.logKind) == .boxing
                            || engine.day?.boxing != nil {
                            Spacer(minLength: gap)
                            timedAndBoxingControls(available: geo.size)
                        } else {
                            // Center the value block in the space between the
                            // progress bar and Log Set so those two gaps match.
                            VStack(spacing: 0) {
                                Spacer(minLength: gap)
                                valuesRow(engine: engine, numeral: numeral)
                                    .offset(y: valueShift)
                                Spacer(minLength: gap)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            if timed {
                                timedAndBoxingControls(available: geo.size)
                                    .padding(.bottom, 4)
                            }
                            if engine.reviewingLoggedSet {
                                if engine.reviewValuesDifferFromLogged {
                                    WatchPrimaryButton(title: "Re-Log Set", height: logHeight) { store.logSet() }
                                        .accessibilityLabel(relogSetLabel(engine))
                                } else {
                                    WatchGhostButton(title: "Logged ✓", height: logHeight) {}
                                        .opacity(0.55)
                                        .disabled(true)
                                        .accessibilityLabel("Logged")
                                }
                            } else if engine.prescribedSetsComplete() && store.editingField == nil {
                                WatchPrimaryButton(title: "Finish Workout", height: logHeight) { store.requestFinish() }
                            } else {
                                WatchPrimaryButton(title: "Log Set", height: logHeight) { store.logSet() }
                                    .accessibilityLabel(logSetLabel(engine))
                            }
                            if let hint = store.logSetHint {
                                Text(hint)
                                    .font(.system(size: 11))
                                    .foregroundStyle(WatchTheme.mute)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.8)
                                    .padding(.top, 4)
                            }
                        }
                    }
                    .padding(.horizontal, WatchScale.sidePad(in: geo.size))
                    .padding(.top, topPad)
                    .padding(.bottom, bottomPad)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                    if showsBelowFold {
                        ScrollView {
                            belowFold
                                .padding(.top, WatchScale.py(12))
                                .padding(.bottom, WatchScale.bottomPad(in: geo.size))
                                .frame(width: geo.size.width)
                        }
                        .scrollIndicators(.hidden)
                    }
                }
            }
            .ignoresSafeArea(edges: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .focusable(true)
        .digitalCrownRotation(
            $store.crownValue,
            from: 0,
            through: store.editingField == nil ? 1 : store.crownRange.upperBound,
            by: store.editingField == nil ? 1 : store.crownStep,
            sensitivity: .low
        )
        .onChange(of: store.crownValue) { value in
            if store.editingField != nil {
                store.applyCrown()
            } else if store.engine.partnerIndex != nil {
                store.previewSupersetPartner(value > 0.5)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.width < -30 { store.swipe(1) }
                    if value.translation.width > 30 { store.swipe(-1) }
                }
        )
    }

    private func infoBlock(engine: SessionEngine, exercise: ExercisePrescription?, titleWidth: CGFloat) -> some View {
        let title = displayTitle(engine: engine, exercise: exercise)
        let lines = ExerciseTitleSplit.lines(
            name: title,
            equipment: exercise?.equipment ?? [],
            fitsOneLine: titleFits(title, width: titleWidth)
        )
        return VStack(spacing: WatchScale.gap > 5 ? 3 : 2) {
            chipRow(engine: engine)
            VStack(spacing: 0) {
                titleLine(lines.first)
                if let second = lines.second {
                    titleLine(second)
                }
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 4) {
                if let icon = EquipmentMap.primaryIcon(
                    equipment: exercise?.equipment ?? [],
                    name: exercise?.name ?? "",
                    boxingDrill: exercise?.boxingDrill == true
                ) {
                    EquipmentIconView(icon: icon, size: 14)
                        .accessibilityHidden(true)
                }
                Text(engine.day?.boxing == nil
                     ? "Exercise \(engine.displayedExerciseIndex + 1) of \(engine.exercises.count) · Set \(engine.currentDraftSetNum) of \(exercise?.prescribedSets ?? 0)"
                     : "Exercise \(engine.exerciseIndex + 1) of \(engine.exercises.count)")
                    .font(.system(size: WatchScale.meta))
                    .foregroundStyle(WatchTheme.mute)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            if engine.day?.boxing == nil {
                SetProgressBar(
                    total: exercise?.prescribedSets ?? 0,
                    current: engine.setNum,
                    completed: completedCount(engine)
                )
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func chipRow(engine: SessionEngine) -> some View {
        let side = engine.sideLabel()
        if engine.supersetLabel != nil || side != nil {
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 4) {
                chipContents(engine: engine, side: side)
              }
              VStack(spacing: 4) {
                chipContents(engine: engine, side: side)
              }
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func chipContents(engine: SessionEngine, side: String?) -> some View {
                if let label = engine.supersetLabel {
                    Text(label.uppercased())
                        .font(.system(size: WatchScale.chip, weight: .bold))
                        .foregroundStyle(WatchTheme.txt)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .padding(.horizontal, max(5, WatchScale.px(6)))
                        .padding(.vertical, 4)
                        .background(WatchTheme.chip)
                        .clipShape(Capsule())
                }
                if let side {
                    Text(side == "First Side" ? "FIRST SIDE" : "OTHER SIDE")
                        .font(.system(size: WatchScale.chip, weight: .bold))
                        .foregroundStyle(Color.black)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .padding(.horizontal, max(5, WatchScale.px(6)))
                        .padding(.vertical, 4)
                        .background(Color.white)
                        .clipShape(Capsule())
                }
    }

    private func displayTitle(engine: SessionEngine, exercise: ExercisePrescription?) -> String {
        if store.screenshotScene == "long-name" {
            return "Dumbbell incline bench press"
        }
        if engine.day?.boxing != nil {
            return engine.day?.title ?? "Boxing"
        }
        return exercise?.name ?? ""
    }

    private func titleLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: WatchScale.title, weight: .bold))
            .tracking(-0.3)
            .foregroundStyle(WatchTheme.txt)
            .multilineTextAlignment(.center)
            .lineLimit(1)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
    }

    private func titleFits(_ text: String, width: CGFloat) -> Bool {
        let font = UIFont.systemFont(ofSize: WatchScale.title, weight: .bold)
        let measured = (text as NSString).size(withAttributes: [
            .font: font,
            .kern: -0.3,
        ]).width
        return measured <= width
    }

    private func completedCount(_ engine: SessionEngine) -> Int {
        guard let exercise = engine.displayedExercise ?? engine.currentExercise else { return 0 }
        return (1...max(exercise.prescribedSets, 1)).filter { engine.logged[exercise.id]?[$0]?.completed == true }.count
    }

    private func valuesRow(engine: SessionEngine, numeral: CGFloat) -> some View {
        let exercise = engine.displayedExercise
        let kind = exercise.map(WorkoutRules.logKind) ?? .strength
        let showWeight = exercise.map(WorkoutRules.showsLoadInput) ?? (kind == .strength)
        return HStack(spacing: 0) {
            switch kind {
            case .strength, .bodyweight:
                valueColumn(field: "reps", unit: "REPS", text: repsText(engine), confirmed: repsConfirmed(engine), numeral: numeral)
                if showWeight {
                    divider
                    valueColumn(field: "weight", unit: weightUnitLabel(engine), text: weightText(engine), confirmed: weightConfirmed(engine), numeral: numeral)
                }
            case .timed, .boxing:
                valueColumn(field: "time", unit: "TIME", text: engine.currentDraft().time ?? exercise?.time ?? "—", confirmed: engine.currentDraft().time != nil, numeral: numeral)
                if let distance = exercise?.distance, !distance.isEmpty {
                    divider
                    valueColumn(field: "distance", unit: "DIST", text: engine.currentDraft().distance ?? distance, confirmed: engine.currentDraft().distance != nil, numeral: numeral)
                }
                if showWeight {
                    divider
                    valueColumn(field: "weight", unit: weightUnitLabel(engine), text: weightText(engine), confirmed: weightConfirmed(engine), numeral: numeral)
                }
            case .distance:
                valueColumn(field: "time", unit: "TIME", text: engine.currentDraft().time ?? engine.currentExercise?.time ?? "—", confirmed: engine.currentDraft().time != nil, numeral: numeral)
                divider
                valueColumn(field: "distance", unit: "DIST", text: engine.currentDraft().distance ?? engine.currentExercise?.distance ?? "—", confirmed: engine.currentDraft().distance != nil, numeral: numeral)
                if showWeight {
                    divider
                    valueColumn(field: "weight", unit: weightUnitLabel(engine), text: weightText(engine), confirmed: weightConfirmed(engine), numeral: numeral)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var divider: some View {
        Rectangle()
            .fill(WatchTheme.track)
            .frame(width: 1, height: WatchScale.py(42))
    }

    private func valueColumn(field: String, unit: String, text: String, confirmed: Bool, numeral: CGFloat = WatchScale.numeral) -> some View {
        let focused = store.editingField == field
        return Button {
            store.beginEdit(field)
        } label: {
            VStack(spacing: 1) {
                Group {
                    if field == "reps" || field == "weight" {
                        IlluminatedNumeral(
                            text: text,
                            size: numeral,
                            tone: numeralTone(field: field, confirmed: confirmed)
                        )
                    } else {
                        Text(text)
                            .font(.system(size: numeral, weight: .bold))
                            .monospacedDigit()
                            .tracking(-1.4)
                            .foregroundStyle(confirmed ? WatchTheme.txt : Color.white.opacity(0.32))
                            .minimumScaleFactor(0.45)
                            .lineLimit(1)
                    }
                }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .overlay {
                        if let outline = outlineColor(field: field, confirmed: confirmed) {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(outline, lineWidth: 1.5)
                        }
                    }
                Text(unit)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(focused ? WatchTheme.txt : WatchTheme.mute)
                    .overlay(alignment: .bottom) {
                        if focused {
                            Rectangle().fill(Color.white).frame(height: 2).offset(y: 2)
                        }
                    }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .highPriorityGesture(LongPressGesture().onEnded { _ in store.recall(field) })
        .accessibilityLabel("\(unit) \(text)")
        .accessibilityAdjustableAction { direction in
            store.beginEdit(field)
            switch direction {
            case .increment:
                store.crownValue += store.crownStep
            case .decrement:
                store.crownValue = max(0, store.crownValue - store.crownStep)
            default:
                break
            }
            store.applyCrown()
        }
        .accessibilityAction(named: "Recall previous") { store.recall(field) }
    }

    private func repsText(_ engine: SessionEngine) -> String {
        if let reps = engine.currentDraft().reps { return "\(reps)" }
        if let reps = engine.placeholderReps() { return "\(reps)" }
        return "—"
    }

    private func weightText(_ engine: SessionEngine) -> String {
        if store.editingField == "weight" {
            return WorkoutRules.formatLoggedWeight(store.crownValue, unit: engine.prefs.unit)
        }
        if let weight = engine.currentDraft().weightLbs ?? engine.placeholderWeightLbs() {
            return WorkoutRules.displayLoggedWeight(totalLbs: weight, unit: engine.prefs.unit)
        }
        return "—"
    }

    private func weightUnitLabel(_ engine: SessionEngine) -> String {
        guard let exercise = engine.displayedExercise ?? engine.currentExercise else {
            return WorkoutRules.displayUnitLabel(unit: engine.prefs.unit).uppercased()
        }
        if WorkoutRules.showsAssistBox(exercise) {
            return "ASSIST"
        }
        let kind = WorkoutRules.loadKind(equipment: exercise.equipment, name: exercise.name, laterality: exercise.laterality)
        if store.editingField == "weight" {
            return WorkoutRules.weightInputLabel(prefs: engine.prefs, kind: kind).uppercased()
        }
        return WorkoutRules.displayUnitLabel(unit: engine.prefs.unit).uppercased()
    }

    private func performanceTone(field: String, confirmed: Bool) -> SetPerformanceTone {
        let engine = store.engine
        switch field {
        case "reps":
            return SetPerformanceColor.repsTone(
                entered: engine.currentDraft().reps,
                suggested: suggestedReps(engine),
                confirmed: confirmed
            )
        case "weight":
            if let exercise = engine.displayedExercise ?? engine.currentExercise, WorkoutRules.showsAssistBox(exercise) {
                return SetPerformanceColor.assistTone(
                    enteredLbs: engine.currentDraft().weightLbs,
                    suggestedLbs: suggestedWeightLbs(engine),
                    confirmed: confirmed
                )
            }
            return SetPerformanceColor.weightTone(
                enteredLbs: engine.currentDraft().weightLbs,
                suggestedLbs: suggestedWeightLbs(engine),
                confirmed: confirmed
            )
        default:
            return .none
        }
    }

    private func numeralTone(field: String, confirmed: Bool) -> IlluminatedNumeral.Tone {
        guard confirmed else { return .ghost }
        return performanceTone(field: field, confirmed: confirmed) == .doubleGreen ? .green : .white
    }

    private func outlineColor(field: String, confirmed: Bool) -> Color? {
        switch performanceTone(field: field, confirmed: confirmed) {
        case .none: return nil
        case .red: return Color(red: 224 / 255, green: 85 / 255, blue: 85 / 255)
        case .yellow: return Color(red: 217 / 255, green: 165 / 255, blue: 49 / 255)
        case .green, .doubleGreen: return Color(red: 78 / 255, green: 201 / 255, blue: 122 / 255)
        }
    }

    private func suggestedReps(_ engine: SessionEngine) -> Int? {
        guard let exercise = engine.displayedExercise ?? engine.currentExercise else { return nil }
        let number = engine.currentDraftSetNum
        if number <= 1 {
            return WorkoutRules.previousPerformance(
                logs: store.history,
                exercise: exercise,
                setNum: 1,
                dayId: engine.day?.id
            )?.reps ?? (exercise.reps > 0 ? exercise.reps : nil)
        }
        return engine.logged[exercise.id]?[number - 1]?.completedReps ?? (exercise.reps > 0 ? exercise.reps : nil)
    }

    private func suggestedWeightLbs(_ engine: SessionEngine) -> Double? {
        guard let exercise = engine.displayedExercise ?? engine.currentExercise else { return nil }
        let setNum = engine.currentDraftSetNum
        let assist = WorkoutRules.showsAssistBox(exercise)
        if setNum <= 1 {
            if let last = WorkoutRules.previousPerformance(
                logs: store.history,
                exercise: exercise,
                setNum: 1,
                dayId: engine.day?.id
            )?.weight, assist ? last >= 0 : last > 0 {
                return last
            }
            return assist ? WorkoutRules.parseAssistTarget(exercise.weight) : WorkoutRules.parseTargetWeight(exercise.weight)
        }
        if let previous = engine.logged[exercise.id]?[setNum - 1]?.completedWeight, assist ? previous >= 0 : previous > 0 {
            return previous
        }
        return assist ? WorkoutRules.parseAssistTarget(exercise.weight) : WorkoutRules.parseTargetWeight(exercise.weight)
    }

    private func repsConfirmed(_ engine: SessionEngine) -> Bool {
        if store.screenshotScene == "exercise" { return false }
        return engine.currentDraft().reps != nil
    }

    private func weightConfirmed(_ engine: SessionEngine) -> Bool {
        if store.screenshotScene == "exercise" { return false }
        return engine.currentDraft().weightLbs != nil
    }

    private func historyReps(_ engine: SessionEngine) -> Int? {
        guard let exercise = engine.currentExercise else { return nil }
        return WorkoutRules.previousPerformance(logs: store.history, exercise: exercise, setNum: engine.setNum, dayId: engine.day?.id)?.reps
    }

    private func historyWeight(_ engine: SessionEngine) -> Double? {
        guard let exercise = engine.currentExercise else { return nil }
        return WorkoutRules.previousPerformance(logs: store.history, exercise: exercise, setNum: engine.setNum, dayId: engine.day?.id)?.weight
    }

    private func logSetLabel(_ engine: SessionEngine) -> String {
        let reps = repsText(engine)
        let weight = weightText(engine)
        if weight == "—" { return "Log set, \(reps) reps" }
        let unit = engine.prefs.unit == .kg ? "kilograms" : "pounds"
        return "Log set, \(reps) reps, \(weight) \(unit)"
    }

    private func relogSetLabel(_ engine: SessionEngine) -> String {
        let reps = repsText(engine)
        let weight = weightText(engine)
        if weight == "—" { return "Re-Log Set, \(reps) reps" }
        let unit = engine.prefs.unit == .kg ? "kilograms" : "pounds"
        return "Re-Log Set, \(reps) reps, \(weight) \(unit)"
    }

    private var showsBelowFold: Bool {
        if store.engine.lastUndo != nil { return true }
        guard let exercise = store.engine.currentExercise else { return false }
        return (1...exercise.prescribedSets).contains { store.engine.logged[exercise.id]?[$0]?.completed == true }
    }

    @ViewBuilder
    private var belowFold: some View {
        if store.engine.lastUndo != nil {
            Button("Undo Set") { store.undo() }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WatchTheme.mute)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        completedSetSelector
    }

    @ViewBuilder
    private var completedSetSelector: some View {
        let engine = store.engine
        if let exercise = engine.currentExercise {
            let done = (1...exercise.prescribedSets).filter { engine.logged[exercise.id]?[$0]?.completed == true }
            if !done.isEmpty {
                HStack(spacing: 4) {
                    ForEach(done, id: \.self) { number in
                        Button("Set \(number)") {
                            store.editingField = nil
                            store.engine.openCompletedSet(number)
                            store.persistAfterReview()
                            store.changed()
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(WatchTheme.mute)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func timedAndBoxingControls(available: CGSize) -> some View {
        let kind = store.engine.currentExercise.map(WorkoutRules.logKind)
        if kind == .timed {
            if store.exerciseTimerRunning {
                Text(WorkoutRules.formatRestClock(store.exerciseTimerSeconds ?? 0))
                    .font(.system(size: 22, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(WatchTheme.txt)
                WatchGhostButton(title: "Stop", height: WatchScale.ghostHeight / 2) { store.stopExerciseTimer() }
            } else {
                WatchGhostButton(title: "Start timer", height: WatchScale.ghostHeight / 2) { store.startExerciseTimer() }
            }
        }
        if kind == .boxing || store.engine.day?.boxing != nil {
            let clock = store.engine.day?.boxing
            let total = clock?.totalRounds ?? store.engine.currentExercise?.rounds ?? 1
            let roundSeconds = store.boxingSecondsLeft ?? clock?.roundSeconds ?? 0
            let roundTotal = store.boxingPhase == "break" ? (clock?.breakSeconds ?? 90) : (clock?.roundSeconds ?? max(roundSeconds, 1))
            WatchCountdownRing(
                diameter: WatchScale.ringDiameter,
                progress: roundTotal > 0 ? CGFloat(roundSeconds) / CGFloat(roundTotal) : 0,
                clock: WorkoutRules.formatRestClock(roundSeconds),
                label: store.boxingPhase == "break" ? "BREAK" : "ROUND"
            )
            .padding(.top, max(4, WatchScale.gap(in: available)))
            Text("ROUND \(store.boxingRound) OF \(total)")
                .font(.system(size: WatchScale.meta, weight: .semibold))
                .foregroundStyle(WatchTheme.mute)
                .padding(.bottom, WatchScale.gap(in: available))
            if store.boxingPhase == "done" {
                WatchPrimaryButton(title: "Done") { store.finishBoxingDay() }
            } else if store.boxingPhase == "break" {
                WatchPrimaryButton(title: "Skip break") { store.skipBoxingPhase() }
            } else if store.boxingTimerRunning {
                WatchPrimaryButton(title: "Complete round") { store.completeBoxingRound() }
                WatchGhostButton(title: "Skip") { store.skipBoxingPhase() }
            } else {
                WatchPrimaryButton(title: "Start round") { store.startBoxingTimer() }
                WatchGhostButton(title: "Complete round") { store.completeBoxingRound() }
            }
        }
    }
}

struct SetProgressBar: View {
    let total: Int
    let current: Int
    let completed: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<max(total, 0), id: \.self) { index in
                Capsule()
                    .fill(index < max(completed, current) ? Color.white : WatchTheme.track)
                    .frame(height: 4)
            }
        }
    }
}

struct FieldEditor: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        VStack(spacing: 4) {
            Text(display)
                .font(.system(size: 36, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(WatchTheme.txt)
            WatchPrimaryButton(title: "Done", height: 38) { store.endEdit() }
        }
        .focusable()
        .digitalCrownRotation(
            $store.crownValue,
            from: 0,
            through: store.crownRange.upperBound,
            by: store.crownStep,
            sensitivity: .medium
        )
        .onChange(of: store.crownValue) { _ in
            store.applyCrown()
        }
    }

    private var display: String {
        if store.editingField == "weight" {
            return "\(WorkoutRules.formatLoggedWeight(store.crownValue)) \(store.engine.prefs.unitLabel)"
        }
        if store.editingField == "time" {
            return WorkoutRules.formatRestClock(Int(store.crownValue.rounded()))
        }
        return String(Int(store.crownValue.rounded()))
    }
}

struct RestScreen: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        let engine = store.engine
        let exercise = engine.currentExercise
        GeometryReader { geo in
            let compact = geo.size.height < 175
            let gap: CGFloat = compact ? 4 : 6
            let nextHeight: CGFloat = compact ? 24 : max(28, WatchScale.py(32))
            let skipHeight: CGFloat = compact ? 32 : 36
            let titleSize = max(WatchScale.meta + 1, WatchScale.pf(13))
            let header = titleSize + WatchScale.meta + 2
            // Skip Rest lays out at its visual height. The 44pt hit area extends
            // into the padding instead of reserving 44pt of stack space.
            let availableForRing = geo.size.height - (header + nextHeight + skipHeight + gap * 3 + 8)
            let ring = max(44, min(WatchScale.ringDiameter, availableForRing.rounded(.down)))
            VStack(spacing: gap) {
                VStack(spacing: 1) {
                    Text(exercise?.name ?? "")
                        .font(.system(size: titleSize, weight: .bold))
                        .foregroundStyle(WatchTheme.txt)
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                    Text("Exercise \(engine.exerciseIndex + 1) of \(engine.exercises.count) · Set \(engine.setNum) of \(exercise?.prescribedSets ?? 0)")
                        .font(.system(size: WatchScale.meta))
                        .foregroundStyle(WatchTheme.mute)
                        .monospacedDigit()
                }
                .fixedSize(horizontal: false, vertical: true)
                WatchCountdownRing(
                    diameter: ring,
                    progress: progress,
                    clock: WorkoutRules.formatRestClock(engine.restRemaining ?? 0),
                    label: "REST"
                )
                HStack {
                    Text("NEXT")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(WatchTheme.mute)
                        .lineLimit(1)
                        .fixedSize()
                    Spacer(minLength: 4)
                    Text(nextLine)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(WatchTheme.txt)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .layoutPriority(1)
                }
                .padding(.horizontal, compact ? 6 : 10)
                .frame(height: nextHeight)
                .background(WatchTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                Button {
                    store.skipRest()
                } label: {
                    Text("Skip Rest")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(WatchTheme.txt)
                        .frame(maxWidth: .infinity)
                        .frame(height: skipHeight)
                        .background(WatchTheme.card)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle().inset(by: -max(0, (44 - skipHeight) / 2)))
                .accessibilityLabel("Skip Rest")
            }
            .padding(.horizontal, WatchScale.sidePad(in: geo.size))
            .padding(.top, 2)
            .padding(.bottom, 6)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        // A vertical TabView page can shrink a GeometryReader to its content and
        // then center that block, which leaves the empty band above the title.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.width > 30 { store.swipe(-1) }
                }
        )
    }

    private var progress: CGFloat {
        let total = CGFloat(store.engine.restTotal ?? 0)
        guard total > 0 else { return 0 }
        return CGFloat(store.engine.restRemaining ?? 0) / total
    }

    private var nextLine: String {
        let engine = store.engine
        let reps = engine.currentDraft().reps ?? engine.placeholderReps()
        let weight = engine.currentDraft().weightLbs ?? engine.placeholderWeightLbs()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-restWeight225") {
            return "12 reps · 225 lbs"
        }
        #endif
        if let reps, let weight {
            return "\(reps) reps · \(WorkoutRules.displayLoggedWeight(totalLbs: weight, unit: engine.prefs.unit)) \(WorkoutRules.displayUnitLabel(unit: engine.prefs.unit))"
        }
        if let reps { return "\(reps) reps" }
        return "Next set"
    }
}

struct MetricsView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        VStack(spacing: WatchScale.gap) {
            HStack(spacing: 0) {
                metric(store.heartRate.map { "\($0)" } ?? "—", unit: "BPM")
                metric(WorkoutRules.formatRestClock(store.engine.elapsedSeconds), unit: "TIME")
            }
            metric(store.calories.map { "\($0)" } ?? "—", unit: "KCAL")
            Spacer(minLength: 0)
            WatchPrimaryButton(title: "Pause") { store.pause() }
                .accessibilityLabel("Pause workout")
            WatchGhostButton(title: "Finish") { store.requestFinish() }
                .accessibilityLabel("Finish workout")
        }
        .padding(.horizontal, WatchScale.sidePad)
        .padding(.bottom, WatchScale.bottomPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func metric(_ value: String, unit: String) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: WatchScale.metricNumeral, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(WatchTheme.txt)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
            Text(unit)
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(WatchTheme.mute)
        }
        .frame(maxWidth: .infinity)
    }
}

struct PauseView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        VStack(spacing: 8) {
            Text("Paused")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(WatchTheme.txt)
            Text(WorkoutRules.formatRestClock(store.engine.elapsedSeconds))
                .font(.system(size: 15, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(WatchTheme.mute)
            WatchPrimaryButton(title: "Resume") { store.resumeFromPause() }
            Button("Finish early") { store.requestFinish() }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WatchTheme.mute)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .padding(.horizontal, 10)
    }
}

struct LeaveWorkoutConfirmView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        VStack(spacing: 8) {
            Text("Leave workout?")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(WatchTheme.txt)
                .multilineTextAlignment(.center)
            Text("Logged sets stay saved.")
                .font(.system(size: 12))
                .foregroundStyle(WatchTheme.mute)
                .multilineTextAlignment(.center)
            WatchPrimaryButton(title: "Leave") { store.confirmLeaveLoggedWorkout() }
            Button("Keep going") { store.cancelLeaveWorkout() }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WatchTheme.mute)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct FinishConfirmView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        let stats = store.engine.summary(heartRate: store.heartRate, calories: store.calories)
        VStack(spacing: 8) {
            Text(stats.incomplete ? "Finish incomplete workout?" : "Finish workout?")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(WatchTheme.txt)
                .multilineTextAlignment(.center)
            if stats.incomplete {
                Text("This will save as incomplete.")
                    .font(.system(size: 12))
                    .foregroundStyle(WatchTheme.mute)
            }
            WatchPrimaryButton(title: "Finish") { store.confirmFinish(early: stats.incomplete) }
            Button("Keep training") { store.cancelFinish() }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WatchTheme.mute)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .padding(.horizontal, 10)
    }
}

private func summaryValue(_ value: String, unit: String) -> some View {
    VStack(spacing: 1) {
        Text(value)
            .font(.system(size: 26, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(WatchTheme.txt)
        Text(unit)
            .font(.system(size: 10, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(WatchTheme.mute)
    }
    .frame(maxWidth: .infinity)
}

struct SummaryView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        let stats = store.engine.summary(heartRate: store.heartRate, calories: store.calories)
        VStack(spacing: 8) {
            Text(stats.incomplete ? "Incomplete workout" : "Workout complete")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(WatchTheme.txt)
                .multilineTextAlignment(.center)
            HStack(spacing: 0) {
                summaryValue("\(stats.setsCompleted)", unit: "SETS")
                summaryValue(WorkoutRules.formatRestClock(stats.durationSeconds), unit: "TIME")
            }
            HStack(spacing: 0) {
                summaryValue(stats.averageHeartRate.map(String.init) ?? "—", unit: "BPM")
                summaryValue(stats.estimatedCalories.map(String.init) ?? "—", unit: "KCAL")
            }
            Spacer(minLength: 0)
            WatchPrimaryButton(title: "Done") { store.leaveSummary() }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
