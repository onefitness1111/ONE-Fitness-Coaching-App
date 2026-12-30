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
                    ForEach(program.programDays.filter { !$0.suggested }) { day in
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

    var body: some View {
        if status != .synced {
            HStack(spacing: 3) {
                Image(systemName: status == .pendingSync ? "arrow.triangle.2.circlepath" : "internaldrive")
                    .font(.system(size: 9, weight: .semibold))
                Text(status == .pendingSync ? "Waiting to sync" : "Saved on Watch")
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(WatchTheme.mute)
            .offset(y: -11)
            .accessibilityLabel(status == .pendingSync ? "Waiting to sync" : "Saved on Watch")
        }
    }
}
