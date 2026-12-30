import SwiftUI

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
    }
}

struct ExerciseView: View {
    @EnvironmentObject var store: WatchSessionStore
    @State private var drag: CGFloat = 0

    var body: some View {
        let engine = store.engine
        let exercise = engine.displayedExercise
        ScrollView {
        VStack(alignment: .leading, spacing: 3) {
            if store.handoffFromPhone {
                Text("Started on iPhone")
                    .font(WatchTheme.body(11))
                    .foregroundStyle(WatchTheme.accent)
            }
            if engine.supersetLabel != nil || engine.superSetCrownLabel != nil {
                ZStack {
                    if let label = engine.supersetLabel {
                        Text(label)
                            .font(WatchTheme.body(10))
                            .tracking(0.4)
                            .foregroundStyle(WatchTheme.mute)
                            .multilineTextAlignment(.center)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .padding(.horizontal, 28)
                            .frame(maxWidth: .infinity)
                    }
                    if engine.superSetCrownLabel != nil {
                        HStack {
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 0) {
                                Text("SUPER")
                                Text("SET")
                            }
                            .font(WatchTheme.body(8))
                            .foregroundStyle(WatchTheme.accent)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(.trailing, 10)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("SUPER SET")
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            Text(exercise?.name ?? "")
                .font(WatchTheme.title(15))
                .foregroundStyle(WatchTheme.txt)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            EquipmentIconRow(icons: EquipmentMap.icons(
                equipment: exercise?.equipment ?? [],
                name: exercise?.name ?? "",
                boxingDrill: exercise?.boxingDrill == true
            ))
            Text("Exercise \(engine.exerciseIndex + 1) of \(engine.exercises.count) · Set \(engine.setNum) of \(exercise?.prescribedSets ?? 0)")
                .font(WatchTheme.body(11))
                .foregroundStyle(WatchTheme.mute)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            Text(engine.sideLabel() ?? " ")
                .font(WatchTheme.title(12))
                .foregroundStyle(WatchTheme.accent)
                .opacity(engine.sideLabel() == nil ? 0 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(engine.sideLabel() == nil)
            if engine.restRunning || (engine.restRemaining ?? 0) > 0 {
                RestBanner()
            }
            if store.editingField != nil {
                FieldEditor()
            } else if engine.currentExercise.map(WorkoutRules.logKind) == .boxing {
                timedAndBoxingControls
            } else if engine.restRunning || (engine.restRemaining ?? 0) > 0 {
                EmptyView()
            } else {
                fields
                WatchPrimaryButton(title: "LOG SET") { store.logSet() }
                if engine.lastUndo != nil {
                    Button("Undo Set") { store.undo() }
                        .font(WatchTheme.body(11))
                        .foregroundStyle(WatchTheme.mute)
                }
            }
            completedSetSelector
            if engine.currentExercise.map(WorkoutRules.logKind) != .boxing {
                timedAndBoxingControls
            }
        }
        .padding(.leading, 2)
        .padding(.trailing, 6)
        .padding(.bottom, 4)
        }
        .scrollIndicators(.hidden)
        .focusable(store.editingField == nil && engine.partnerIndex != nil)
        .digitalCrownRotation(
            Binding(
                get: { engine.crownPreviewPartner ? 1.0 : 0.0 },
                set: { store.engine.setCrownPreview($0 > 0.5) }
            ),
            from: 0,
            through: 1,
            by: 1,
            sensitivity: .low
        )
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.width < -30 { store.swipe(1) }
                    if value.translation.width > 30 { store.swipe(-1) }
                }
        )
    }

    @ViewBuilder
    private var fields: some View {
        let engine = store.engine
        let kind = engine.currentExercise.map(WorkoutRules.logKind) ?? .strength
        HStack(spacing: 6) {
            switch kind {
            case .strength, .bodyweight:
                fieldBox(
                    title: "reps",
                    value: engine.currentDraft().reps.map(String.init),
                    placeholder: engine.placeholderReps().map { "\($0) reps" },
                    field: "reps"
                )
                if kind == .strength {
                    fieldBox(
                        title: "lbs",
                        value: engine.currentDraft().weightLbs.map { WorkoutRules.displayLoggedWeight(totalLbs: $0) },
                        placeholder: engine.placeholderWeightLbs().map { "\(WorkoutRules.displayLoggedWeight(totalLbs: $0)) lbs" },
                        field: "weight"
                    )
                }
            case .timed, .boxing:
                fieldBox(
                    title: "time",
                    value: engine.currentDraft().time,
                    placeholder: engine.currentExercise?.time,
                    field: "time"
                )
                if let distance = engine.currentExercise?.distance, !distance.isEmpty {
                    fieldBox(
                        title: "dist",
                        value: engine.currentDraft().distance,
                        placeholder: distance,
                        field: "distance"
                    )
                }
            case .distance:
                fieldBox(
                    title: "time",
                    value: engine.currentDraft().time,
                    placeholder: engine.currentExercise?.time,
                    field: "time"
                )
                fieldBox(
                    title: "dist",
                    value: engine.currentDraft().distance,
                    placeholder: engine.currentExercise?.distance,
                    field: "distance"
                )
            }
        }
    }

    private func fieldBox(title: String, value: String?, placeholder: String?, field: String) -> some View {
        let filled = value?.isEmpty == false
        return VStack(spacing: 2) {
            Text(filled ? value! : (placeholder ?? title))
                .font(WatchTheme.title(14))
                .foregroundStyle(filled ? WatchTheme.txt : WatchTheme.placeholder)
            Text(title)
                .font(WatchTheme.body(9))
                .foregroundStyle(WatchTheme.mute)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(WatchTheme.line, lineWidth: 1)
        )
        .onTapGesture { store.beginEdit(field) }
        .onLongPressGesture { store.recall(field) }
    }

    @ViewBuilder
    private var completedSetSelector: some View {
        let engine = store.engine
        if let exercise = engine.currentExercise {
            let done = (1...exercise.prescribedSets).filter { engine.logged[exercise.id]?[$0]?.completed == true }
            if !done.isEmpty {
                HStack(spacing: 4) {
                    ForEach(done, id: \.self) { number in
                        Button("Set \(number)") { store.engine.openCompletedSet(number); store.objectWillChange.send() }
                            .font(WatchTheme.body(10))
                            .foregroundStyle(WatchTheme.mute)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var timedAndBoxingControls: some View {
        let kind = store.engine.currentExercise.map(WorkoutRules.logKind)
        if kind == .timed {
            if store.exerciseTimerRunning {
                Text("Timer \(WorkoutRules.formatRestClock(store.exerciseTimerSeconds ?? 0))")
                    .font(WatchTheme.title(12))
                    .foregroundStyle(WatchTheme.txt)
            } else {
                Button("Start timer") { store.startExerciseTimer() }
                    .font(WatchTheme.body(12))
                    .foregroundStyle(WatchTheme.txt)
            }
        }
        if kind == .boxing || store.engine.day?.boxing != nil {
            let clock = store.engine.day?.boxing
            let total = clock?.totalRounds ?? store.engine.currentExercise?.rounds ?? 1
            let roundSeconds = store.boxingSecondsLeft ?? clock?.roundSeconds ?? 0
            Text("Round \(store.boxingRound) of \(total)")
                .font(WatchTheme.title(13))
                .foregroundStyle(WatchTheme.txt)
            Text(store.boxingPhase == "break" ? "Break \(WorkoutRules.formatRestClock(roundSeconds))" : "Round \(WorkoutRules.formatRestClock(roundSeconds))")
                .font(WatchTheme.display(22))
                .foregroundStyle(WatchTheme.txt)
            Text("Break \(WorkoutRules.formatRestClock(clock?.breakSeconds ?? 90))")
                .font(WatchTheme.body(11))
                .foregroundStyle(WatchTheme.mute)
            if store.boxingTimerRunning || store.boxingPhase == "done" {
                Button("Skip") { store.skipBoxingPhase() }
                    .font(WatchTheme.body(12))
                    .foregroundStyle(WatchTheme.mute)
            } else {
                WatchPrimaryButton(title: "Start round") { store.startBoxingTimer() }
            }
        }
    }
}

struct FieldEditor: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        VStack(spacing: 3) {
            Text(store.editingField == "weight" ? "Weight" : (store.editingField ?? "").capitalized)
                .font(WatchTheme.body(11))
                .foregroundStyle(WatchTheme.mute)
            Text(display)
                .font(WatchTheme.display(24))
                .foregroundStyle(WatchTheme.txt)
            Text("Turn the Digital Crown")
                .font(WatchTheme.body(10))
                .foregroundStyle(WatchTheme.placeholder)
            WatchPrimaryButton(title: "Done") { store.endEdit() }
        }
        .focusable()
        .digitalCrownRotation(
            $store.crownValue,
            from: 0,
            through: store.editingField == "weight" ? 500 : 100,
            by: store.editingField == "weight" ? 2.5 : 1,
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

struct RestBanner: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Rest \(WorkoutRules.formatRestClock(store.engine.restRemaining ?? 0))")
                .font(WatchTheme.title(13))
                .foregroundStyle(WatchTheme.txt)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                store.skipRest()
            } label: {
                Text("Skip Rest")
                    .font(WatchTheme.body(11))
                    .foregroundStyle(WatchTheme.txt)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(WatchTheme.line, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }
}

struct MetricsView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let label = store.bannerLabel { SampleBanner(label: label) }
            Text("Metrics")
                .font(WatchTheme.title(14))
                .foregroundStyle(WatchTheme.txt)
            metric("Heart rate", store.heartRate.map { "\($0) bpm" } ?? "—")
            metric("Elapsed", WorkoutRules.formatRestClock(store.engine.elapsedSeconds))
            metric("Calories", store.calories.map { "\($0) kcal" } ?? "—")
            WatchPrimaryButton(title: "Pause") { store.pause() }
            Button("Finish") { store.requestFinish() }
                .font(WatchTheme.body(12))
                .foregroundStyle(WatchTheme.warning)
        }
        .padding(.horizontal, 4)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(WatchTheme.body(10))
                .foregroundStyle(WatchTheme.mute)
            Text(value)
                .font(WatchTheme.display(22))
                .foregroundStyle(WatchTheme.txt)
        }
    }
}

struct PauseView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        VStack(spacing: 8) {
            if let label = store.bannerLabel { SampleBanner(label: label) }
            Text("Paused")
                .font(WatchTheme.display(24))
                .foregroundStyle(WatchTheme.txt)
            Text(WorkoutRules.formatRestClock(store.engine.elapsedSeconds))
                .font(WatchTheme.body(13))
                .foregroundStyle(WatchTheme.mute)
            WatchPrimaryButton(title: "Resume") { store.resumeFromPause() }
            Button("Finish early") { store.requestFinish() }
                .font(WatchTheme.body(12))
                .foregroundStyle(WatchTheme.warning)
        }
    }
}

struct FinishConfirmView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        let stats = store.engine.summary(heartRate: store.heartRate, calories: store.calories)
        VStack(spacing: 8) {
            if let label = store.bannerLabel { SampleBanner(label: label) }
            Text(stats.incomplete ? "Finish incomplete workout?" : "Finish workout?")
                .font(WatchTheme.title(14))
                .foregroundStyle(WatchTheme.txt)
                .multilineTextAlignment(.center)
            if stats.incomplete {
                Text("This will save as incomplete.")
                    .font(WatchTheme.body(11))
                    .foregroundStyle(WatchTheme.warning)
            }
            WatchPrimaryButton(title: "Finish") { store.confirmFinish(early: stats.incomplete) }
            Button("Keep training") {
                store.cancelFinish()
            }
            .font(WatchTheme.body(12))
            .foregroundStyle(WatchTheme.mute)
        }
    }
}

struct SummaryView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        let stats = store.engine.summary(heartRate: store.heartRate, calories: store.calories)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if let label = store.bannerLabel { SampleBanner(label: label) }
                Text(stats.incomplete ? "Incomplete workout" : "Workout complete")
                    .font(WatchTheme.title(14))
                    .foregroundStyle(stats.incomplete ? WatchTheme.warning : WatchTheme.txt)
                Text("\(stats.setsCompleted) of \(stats.setsPrescribed) sets")
                    .font(WatchTheme.body(12))
                    .foregroundStyle(WatchTheme.txt)
                Text("Duration \(WorkoutRules.formatRestClock(stats.durationSeconds))")
                    .font(WatchTheme.body(12))
                    .foregroundStyle(WatchTheme.txt)
                if let hr = stats.averageHeartRate {
                    Text("Heart rate \(hr) bpm")
                        .font(WatchTheme.body(12))
                        .foregroundStyle(WatchTheme.txt)
                }
                if let kcal = stats.estimatedCalories {
                    Text("Calories \(kcal)")
                        .font(WatchTheme.body(12))
                        .foregroundStyle(WatchTheme.txt)
                }
                SyncChip(status: store.syncStatus)
            }
        }
    }
}
