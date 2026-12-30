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
        ZStack {
            WatchTheme.bg.ignoresSafeArea()
            if !store.signedIn && !store.sampleData {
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
            } else {
                HomeView()
            }
        }
        .animation(WatchTheme.luxury, value: store.engine.phase)
        .animation(WatchTheme.luxury, value: store.chooseDay)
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
