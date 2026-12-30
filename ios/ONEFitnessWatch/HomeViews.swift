import SwiftUI

struct HomeView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ONE Fitness")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(WatchTheme.txt)
            Text("Coaching App")
                .font(.system(size: 12))
                .foregroundStyle(WatchTheme.mute)
            Spacer(minLength: 0)
            if store.hasActiveWorkout {
                WatchPrimaryButton(title: "Resume Workout") { store.resume() }
            }
            WatchPrimaryButton(title: "Start Next Workout") { store.startNextWorkout() }
            WatchGhostButton(title: "Choose Workout Day") { store.chooseDay = true }
            WatchGhostButton(title: "Help") { store.showHelp = true }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }
}

struct ChooseDayView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Choose Workout Day")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(WatchTheme.txt)
                ForEach(store.programs.filter { $0.status == "active" }) { program in
                    ForEach(CycleLogic.choosableDays(program: program)) { day in
                        Button {
                            store.chooseDay = false
                            store.start(program: program, day: day)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(day.title)
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(WatchTheme.txt)
                                Text(program.name)
                                    .font(.system(size: 11))
                                    .foregroundStyle(WatchTheme.mute)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(WatchTheme.card)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("Back") { store.chooseDay = false }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WatchTheme.mute)
            }
            .padding(.horizontal, 10)
        }
        .scrollIndicators(.hidden)
    }
}

struct SyncChip: View {
    let status: SyncStatus
    var reconnect: Bool = false
    var offline: Bool = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
            Text(label)
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(WatchTheme.mute)
        .offset(y: -11)
        .accessibilityLabel(label)
    }

    private var label: String {
        if reconnect || status == .actionRequired { return "Reconnect iPhone" }
        if status == .synced { return "Synced" }
        if status == .pendingSync { return "Waiting to sync" }
        if offline { return "Saved on Watch" }
        return "Saved on Watch"
    }

    private var icon: String {
        if reconnect || status == .actionRequired { return "iphone.slash" }
        if status == .synced { return "checkmark" }
        if status == .pendingSync { return "arrow.triangle.2.circlepath" }
        return "internaldrive"
    }
}
