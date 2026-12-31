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
                        if !store.centersWorkoutTips, store.tips.current?.isFullScreen != true, let hint = store.tips.hint {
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
                    if store.centersWorkoutTips {
                        if let tip = store.tips.current, tip.isFullScreen {
                            TipOverlay(tip: tip)
                        } else if let hint = store.tips.hint {
                            CenteredHintOverlay(tip: hint)
                        }
                    } else if let tip = store.tips.current, tip.isFullScreen {
                        TipOverlay(tip: tip)
                    }
                }
            }
            // The workout page is proposed a frame that starts below the
            // status row. Ignoring the top safe area while the workout is
            // active lets that page start under the status controls.
            .ignoresSafeArea(edges: store.showsWorkoutBackButton ? .top : [])
            .toolbar {
                if store.screenshotScene != "icons" {
                    if store.showsWorkoutBackButton {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                store.requestLeaveWorkout()
                            } label: {
                                Image(systemName: "chevron.backward")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(WatchTheme.txt)
                                    .frame(width: 18, height: 18)
                                    .background(Circle().fill(Color.white.opacity(0.16)))
                            }
                            .buttonStyle(.plain)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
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
        // NavigationStack proposes the workout page below a safe area that
        // starts under the status row. Ignoring it lets the page use the
        // real status-row inset instead of leaving that band empty.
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
