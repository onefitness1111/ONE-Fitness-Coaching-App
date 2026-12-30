import SwiftUI

struct HomeView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if let label = store.bannerLabel { SampleBanner(label: label) }
                Text("ONE Fitness")
                    .font(WatchTheme.display(18))
                    .foregroundStyle(WatchTheme.txt)
                Text("Coaching App")
                    .font(WatchTheme.body(11))
                    .foregroundStyle(WatchTheme.mute)
                SyncChip(status: store.syncStatus)
                if store.hasActiveWorkout {
                    WatchPrimaryButton(title: "Resume Workout") { store.resume() }
                }
                WatchPrimaryButton(title: "Start Next Workout") { store.startNextWorkout() }
                Button {
                    store.showHelp = true
                } label: {
                    Text("Help")
                        .font(WatchTheme.title(12))
                        .foregroundStyle(WatchTheme.txt)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(WatchTheme.line, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                Button {
                    store.chooseDay = true
                } label: {
                    Text("Choose Workout Day")
                        .font(WatchTheme.title(12))
                        .foregroundStyle(WatchTheme.txt)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(WatchTheme.line, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 6)
        }
    }
}

struct ChooseDayView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let label = store.bannerLabel { SampleBanner(label: label) }
                Text("Choose Workout Day")
                    .font(WatchTheme.title(14))
                    .foregroundStyle(WatchTheme.txt)
                ForEach(store.programs) { program in
                    ForEach(program.programDays.filter { !$0.suggested }) { day in
                        Button {
                            store.chooseDay = false
                            store.start(program: program, day: day)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(day.title)
                                    .font(WatchTheme.title(13))
                                    .foregroundStyle(WatchTheme.txt)
                                Text(program.name)
                                    .font(WatchTheme.body(11))
                                    .foregroundStyle(WatchTheme.mute)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(WatchTheme.line, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("Back") { store.chooseDay = false }
                    .font(WatchTheme.body(12))
                    .foregroundStyle(WatchTheme.mute)
            }
        }
    }
}

struct SyncChip: View {
    let status: SyncStatus
    var compact: Bool = false

    var label: String {
        switch status {
        case .savedLocally: return "Saved locally"
        case .pendingSync: return "Pending sync"
        case .synced: return "Synced"
        }
    }

    var body: some View {
        Text(label)
            .font(WatchTheme.body(compact ? 9 : 10))
            .foregroundStyle(status == .pendingSync ? WatchTheme.warning : WatchTheme.txt)
            .padding(.horizontal, compact ? 4 : 6)
            .padding(.vertical, compact ? 1 : 2)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(status == .pendingSync ? WatchTheme.warning : WatchTheme.line, lineWidth: 1)
            )
    }
}
