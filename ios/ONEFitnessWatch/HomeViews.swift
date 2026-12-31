import SwiftUI

struct HomeView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("ONE Fitness")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(WatchTheme.txt)
                Text("Coaching App")
                    .font(.system(size: 12))
                    .foregroundStyle(WatchTheme.mute)
                if store.hasActiveWorkout {
                    WatchPrimaryButton(title: "Resume Workout") { store.resume() }
                }
                WatchPrimaryButton(title: "Start Next Workout") { store.startNextWorkout() }
                WatchGhostButton(title: "Choose Workout Day") { store.chooseDay = true }
                WatchGhostButton(title: "Help") { store.showHelp = true }
                if store.syncStatus == .heldChanges {
                    WatchGhostButton(title: "Couldn't save") { store.showRejectedChanges = true }
                }
                if let message = store.statusMessage, !message.isEmpty {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(WatchTheme.mute)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .scrollIndicators(.hidden)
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
                    .onAppear { store.refreshProgramsIfNeeded(force: true) }
                if store.programs.filter({ $0.status == "active" }).allSatisfy({ CycleLogic.choosableDays(program: $0).isEmpty }) {
                    Text("No workout day is ready.")
                        .font(.system(size: 12))
                        .foregroundStyle(WatchTheme.mute)
                }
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
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .scrollIndicators(.hidden)
    }
}

struct SyncChip: View {
    let status: SyncStatus
    var reconnect: Bool = false
    var offline: Bool = false
    var iconOnly: Bool = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
            if !iconOnly {
                Text(label)
                    .font(.system(size: 10, weight: .medium))
            }
        }
        .foregroundStyle(WatchTheme.mute)
        .offset(y: -11)
        .accessibilityLabel(label)
    }

    private var label: String {
        if reconnect || status == .actionRequired { return "Reconnect iPhone" }
        if status == .heldChanges { return "Couldn't save" }
        if status == .synced { return "Synced" }
        if status == .pendingSync { return "Waiting to sync" }
        if offline { return "Saved on Watch" }
        return "Saved on Watch"
    }

    private var icon: String {
        if reconnect || status == .actionRequired { return "iphone.slash" }
        if status == .heldChanges { return "exclamationmark.circle" }
        if status == .synced { return "checkmark" }
        if status == .pendingSync { return "arrow.triangle.2.circlepath" }
        return "internaldrive"
    }
}

struct RejectedChangesView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Couldn't save")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(WatchTheme.txt)
            Text("\(store.runtime.sync.queue.deadLetters.count) set changes couldn't save. Retry them, or dismiss and keep the workout on this watch.")
                .font(.system(size: 13))
                .foregroundStyle(WatchTheme.bodyText)
            Spacer(minLength: 0)
            WatchPrimaryButton(title: "Retry") { store.retryRejectedChanges() }
            WatchGhostButton(title: "Dismiss") { store.dismissRejectedChanges() }
            Button("Back") { store.showRejectedChanges = false }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WatchTheme.mute)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }
}
