import SwiftUI
import WatchKit
import HealthKit

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in
            if let store = WatchSessionStore.sharedForLaunch {
                store.handleWatchAppStart(workoutConfiguration)
            } else {
                HealthWorkoutController.shared.handleLaunch(workoutConfiguration)
            }
        }
    }
}

@main
struct ONEFitnessWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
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
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ZStack {
                WatchTheme.bg.ignoresSafeArea()
                if store.screenshotScene == "icons" {
                    EquipmentIconSheet()
                        .onAppear { IconSheetExport.write() }
                } else {
                    VStack(spacing: 4) {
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
                            } else if store.confirmLeaveWorkout {
                                LeaveWorkoutConfirmView()
                            } else if store.showingWorkout {
                                WorkoutPager()
                            } else if store.chooseDay {
                                ChooseDayView()
                            } else if store.showHelp {
                                HelpView()
                            } else if store.showRejectedChanges {
                                RejectedChangesView()
                            } else {
                                HomeView()
                            }
                        }
                    }
                    if let tip = store.tips.current, tip.isFullScreen {
                        TipOverlay(tip: tip)
                    }
                }
            }
            .toolbar {
                if store.screenshotScene != "icons" {
                    if store.showsWorkoutBackButton {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                store.requestLeaveWorkout()
                            } label: {
                                Image(systemName: "chevron.backward")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(WatchTheme.txt)
                            }
                            .accessibilityLabel("Back")
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            SyncChip(
                                status: store.syncStatus,
                                reconnect: store.statusMessage == "Reconnect iPhone",
                                offline: store.offline,
                                iconOnly: true
                            )
                        }
                    } else {
                        ToolbarItem(placement: .topBarLeading) {
                            SyncChip(
                                status: store.syncStatus,
                                reconnect: store.statusMessage == "Reconnect iPhone",
                                offline: store.offline
                            )
                        }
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
        .onChange(of: scenePhase) { phase in
            if phase == .active { store.refreshProgramsIfNeeded() }
        }
    }
}

struct SignInView: View {
    var body: some View {
        VStack(spacing: 8) {
            Text("ONE Fitness")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(WatchTheme.txt)
            Text("Open ONE Fitness on iPhone to authorize this watch. Your password stays on the phone.")
                .font(.system(size: 12))
                .foregroundStyle(WatchTheme.mute)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}
