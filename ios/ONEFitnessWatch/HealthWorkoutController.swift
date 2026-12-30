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
    private var savingAttemptId = ""

    func start(attemptId: String = "", activityType: HKWorkoutActivityType = .traditionalStrengthTraining) {
        if !activeAttemptId.isEmpty, activeAttemptId == attemptId, session != nil { return }
        activeAttemptId = attemptId
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let types: Set<HKSampleType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKObjectType.workoutType(),
        ]
        healthStore.requestAuthorization(toShare: [HKObjectType.workoutType()], read: types) { [weak self] ok, _ in
            guard ok else { return }
            self?.beginSession(activityType: activityType)
        }
    }

    func pause() { session?.pause() }
    func resume() { session?.resume() }

    func end(attemptId: String) {
        let id = attemptId.isEmpty ? activeAttemptId : attemptId
        guard !id.isEmpty else {
            session?.end()
            return
        }
        guard !savedAttemptIds.contains(id), savingAttemptId != id else {
            session?.end()
            return
        }
        savingAttemptId = id
        session?.end()
        builder?.endCollection(withEnd: Date()) { [weak self] success, _ in
            guard success else {
                self?.savingAttemptId = ""
                return
            }
            self?.builder?.finishWorkout { workout, _ in
                if workout != nil {
                    self?.savedAttemptIds.insert(id)
                }
                self?.savingAttemptId = ""
            }
        }
    }

    private func beginSession(activityType: HKWorkoutActivityType) {
        let config = HKWorkoutConfiguration()
        config.activityType = activityType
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
        } catch {
            // Metrics stay optional. Logging still works without HealthKit.
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {}

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        session = nil
        builder = nil
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let heartStats = workoutBuilder.statistics(for: HKQuantityType(.heartRate))
        let heart = heartStats?.mostRecentQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        let average = heartStats?.averageQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        let energy = workoutBuilder.statistics(for: HKQuantityType(.activeEnergyBurned))?
            .sumQuantity()?
            .doubleValue(for: .kilocalorie())
        Task { @MainActor in
            if let heart { self.store?.heartRate = Int(heart.rounded()) }
            if let energy { self.store?.calories = Int(energy.rounded()) }
            _ = average
        }
    }
}
