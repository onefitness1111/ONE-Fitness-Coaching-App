import SwiftUI

@main
struct ONEFitnessWatchApp: App {
    @StateObject private var store = WatchSessionStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .onAppear { store.bootstrap() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        NavigationStack {
            ZStack {
                WatchTheme.bg.ignoresSafeArea()
                VStack(spacing: 2) {
                    if store.tips.current?.isFullScreen != true, let hint = store.tips.hint {
                        HintBanner(tip: hint)
                    }
                    Group {
                        if !store.signedIn && !store.sampleData && !store.testAccountData {
                            SignInView()
                        } else if store.engine.phase == .summary {
                            SummaryView()
                        } else if store.engine.phase == .finishing {
                            FinishConfirmView()
                        } else if store.engine.phase == .paused {
                            PauseView()
                        } else if store.showingWorkout {
                            WorkoutPager()
                        } else if store.chooseDay {
                            ChooseDayView()
                        } else if store.showHelp {
                            HelpView()
                        } else {
                            HomeView()
                        }
                    }
                }
                if let tip = store.tips.current, tip.isFullScreen {
                    TipOverlay(tip: tip)
                }
                if let label = store.bannerLabel {
                    VStack {
                        Spacer()
                        Text(label)
                            .font(WatchTheme.body(6))
                            .foregroundStyle(WatchTheme.warning.opacity(0.7))
                            .padding(.bottom, 1)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .toolbar {
                if store.showingWorkout {
                    ToolbarItem(placement: .topBarLeading) {
                        SyncChip(status: store.syncStatus, compact: true)
                    }
                }
            }
        }
        .animation(WatchTheme.luxury, value: store.engine.phase)
        .animation(WatchTheme.luxury, value: store.chooseDay)
        .onChange(of: store.engine.phase) { _ in store.refreshTips() }
        .onChange(of: store.editingField) { _ in store.refreshTips() }
        .onChange(of: store.chooseDay) { _ in store.refreshTips() }
        .onChange(of: store.showMetrics) { _ in store.refreshTips() }
    }
}

struct SignInView: View {
    var body: some View {
        VStack(spacing: 8) {
            Text("ONE Fitness")
                .font(WatchTheme.display(22))
                .foregroundStyle(WatchTheme.txt)
            Text("Coaching App")
                .font(WatchTheme.body(11))
                .foregroundStyle(WatchTheme.mute)
            Text("Open ONE Fitness on iPhone to authorize this watch. Your password stays on the phone.")
                .font(WatchTheme.body(12))
                .foregroundStyle(WatchTheme.mute)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}
