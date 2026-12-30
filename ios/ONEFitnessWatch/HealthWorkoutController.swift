import Foundation
import HealthKit

final class HealthWorkoutController: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    static let shared = HealthWorkoutController()
    weak var store: WatchSessionStore?

    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?

    private var activeAttemptId = ""
    private var savedAttemptIds = Set<String>()

    func start(attemptId: String = "") {
        activeAttemptId = attemptId
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let types: Set<HKSampleType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKObjectType.workoutType(),
        ]
        healthStore.requestAuthorization(toShare: [HKObjectType.workoutType()], read: types) { [weak self] _, _ in
            self?.beginSession()
        }
    }

    func pause() { session?.pause() }
    func resume() { session?.resume() }

    func end(attemptId: String) {
        let id = attemptId.isEmpty ? activeAttemptId : attemptId
        guard !id.isEmpty, !savedAttemptIds.contains(id) else {
            session?.end()
            return
        }
        savedAttemptIds.insert(id)
        session?.end()
        builder?.endCollection(withEnd: Date()) { [weak self] _, _ in
            self?.builder?.finishWorkout { _, _ in }
        }
    }

    private func beginSession() {
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .indoor
        do {
            let session = try HKWorkoutSession(healthStore: healthStore, configuration: config)
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: config)
            session.delegate = self
            builder.delegate = self
            self.session = session
            self.builder = builder
            session.startActivity(with: Date())
            builder.beginCollection(withStart: Date()) { _, _ in }
            if #available(watchOS 10.0, *) {
                session.startMirroringToCompanionDevice { _, _ in }
            }
        } catch {
            // Metrics stay optional. Logging still works without HealthKit.
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {}

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {}

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let heart = workoutBuilder.statistics(for: HKQuantityType(.heartRate))?
            .mostRecentQuantity()?
            .doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        let energy = workoutBuilder.statistics(for: HKQuantityType(.activeEnergyBurned))?
            .sumQuantity()?
            .doubleValue(for: .kilocalorie())
        Task { @MainActor in
            if let heart { self.store?.heartRate = Int(heart.rounded()) }
            if let energy { self.store?.calories = Int(energy.rounded()) }
        }
    }
}
