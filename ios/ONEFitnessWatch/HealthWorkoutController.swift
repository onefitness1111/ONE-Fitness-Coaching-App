import Foundation
import HealthKit

final class HealthWorkoutController: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    static let shared = HealthWorkoutController()
    weak var store: WatchSessionStore?

    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?

    private var activeAttemptId = ""
    private var savingAttemptId = ""
    private var pendingConfiguration: HKWorkoutConfiguration?

    private let attemptMetadataKey = "ONEFitnessAttemptId"

    func start(attemptId: String = "", activityType: HKWorkoutActivityType = .traditionalStrengthTraining) {
        if !activeAttemptId.isEmpty, activeAttemptId == attemptId, session != nil { return }
        if session != nil, activeAttemptId != attemptId {
            end(attemptId: activeAttemptId)
        }
        activeAttemptId = attemptId
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let types: Set<HKSampleType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKObjectType.workoutType(),
        ]
        healthStore.requestAuthorization(toShare: [HKObjectType.workoutType()], read: types) { [weak self] _, _ in
            guard let self else { return }
            let status = self.healthStore.authorizationStatus(for: HKObjectType.workoutType())
            guard status == .sharingAuthorized else { return }
            self.beginSession(activityType: activityType)
        }
    }

    func recoverActiveWorkoutSession() {
        healthStore.recoverActiveWorkoutSession { [weak self] session, _ in
            guard let self, let session else { return }
            self.session = session
            self.builder = session.associatedWorkoutBuilder()
            session.delegate = self
            self.builder?.delegate = self
        }
    }

    func handleLaunch(_ configuration: HKWorkoutConfiguration) {
        pendingConfiguration = configuration
        start(attemptId: activeAttemptId, activityType: configuration.activityType)
    }

    func pause() { session?.pause() }
    func resume() { session?.resume() }

    func end(attemptId: String) {
        let id = attemptId.isEmpty ? activeAttemptId : attemptId
        guard !id.isEmpty else {
            session?.end()
            savingAttemptId = ""
            return
        }
        let phoneSaved = UserDefaults.standard.bool(forKey: "hk-phone-saved-\(id)")
        if !HealthDecision.shouldRecord(attemptId: id, alreadySaved: alreadySaved(id) ? [id] : [], phoneAlreadySaved: phoneSaved) {
            session?.end()
            return
        }
        guard savingAttemptId != id else {
            session?.end()
            return
        }
        savingAttemptId = id
        session?.end()
        guard let builder else {
            savingAttemptId = ""
            return
        }
        builder.endCollection(withEnd: Date()) { [weak self] success, _ in
            guard success else {
                self?.savingAttemptId = ""
                return
            }
            builder.addMetadata([self?.attemptMetadataKey ?? "ONEFitnessAttemptId": id]) { _, _ in
                builder.finishWorkout { workout, _ in
                    if workout != nil {
                        self?.markSaved(id)
                    }
                    self?.savingAttemptId = ""
                }
            }
        }
    }

    private func alreadySaved(_ id: String) -> Bool {
        UserDefaults.standard.bool(forKey: "hk-saved-\(id)")
    }

    private func markSaved(_ id: String) {
        UserDefaults.standard.set(true, forKey: "hk-saved-\(id)")
    }

    private func beginSession(activityType: HKWorkoutActivityType) {
        let config = pendingConfiguration ?? HKWorkoutConfiguration()
        config.activityType = activityType
        config.locationType = .indoor
        pendingConfiguration = nil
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
        savingAttemptId = ""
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
            if let average { self.store?.averageHeartRate = Int(average.rounded()) }
            if let energy { self.store?.calories = Int(energy.rounded()) }
        }
    }
}
