import Foundation
import HealthKit

final class HealthWorkoutController: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    static let shared = HealthWorkoutController()
    weak var store: WatchSessionStore?

    private let healthStore = HKHealthStore()
    private let lock = NSLock()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?

    private var activeAttemptId = ""
    private var savingAttemptId = ""
    private var pendingConfiguration: HKWorkoutConfiguration?
    private var discardedAttemptIds: Set<String> = []
    private var authorizationAttemptId = ""

    private let attemptMetadataKey = "ONEFitnessAttemptId"

    func start(attemptId: String = "", activityType: HKWorkoutActivityType = .traditionalStrengthTraining) {
        lock.lock()
        if !activeAttemptId.isEmpty, activeAttemptId == attemptId, session != nil {
            lock.unlock()
            return
        }
        let previous = activeAttemptId
        let shouldEndPrevious = session != nil && activeAttemptId != attemptId
        lock.unlock()
        // End the previous attempt while it is still the active one, then
        // mark the new attempt active so the finish callback cannot clear it.
        if shouldEndPrevious {
            end(attemptId: previous)
        }
        lock.lock()
        activeAttemptId = attemptId
        authorizationAttemptId = attemptId
        discardedAttemptIds.remove(attemptId)
        lock.unlock()
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let types: Set<HKSampleType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKObjectType.workoutType(),
        ]
        healthStore.requestAuthorization(toShare: [HKObjectType.workoutType()], read: types) { [weak self] _, _ in
            guard let self else { return }
            self.lock.lock()
            let stillCurrent = self.authorizationAttemptId == attemptId && !self.discardedAttemptIds.contains(attemptId)
            self.lock.unlock()
            guard stillCurrent else { return }
            let status = self.healthStore.authorizationStatus(for: HKObjectType.workoutType())
            guard status == .sharingAuthorized else { return }
            self.beginSession(activityType: activityType, attemptId: attemptId)
        }
    }

    func recoverActiveWorkoutSession() {
        healthStore.recoverActiveWorkoutSession { [weak self] session, _ in
            guard let self, let session else { return }
            self.lock.lock()
            self.session = session
            self.builder = session.associatedWorkoutBuilder()
            session.delegate = self
            self.builder?.delegate = self
            self.lock.unlock()
        }
    }

    func handleLaunch(_ configuration: HKWorkoutConfiguration) {
        pendingConfiguration = configuration
        start(attemptId: activeAttemptId, activityType: configuration.activityType)
    }

    func pause() { session?.pause() }
    func resume() { session?.resume() }

    func discard(attemptId: String) {
        let id = attemptId.isEmpty ? activeAttemptId : attemptId
        lock.lock()
        discardedAttemptIds.insert(id)
        authorizationAttemptId = ""
        let builder = self.builder
        let session = self.session
        self.session = nil
        self.builder = nil
        activeAttemptId = ""
        savingAttemptId = ""
        lock.unlock()
        builder?.discardWorkout()
        session?.end()
    }

    private func clearIfEndingCurrent(attemptId: String, endingBuilder: HKLiveWorkoutBuilder?) {
        guard HealthDecision.shouldClearActiveSession(activeAttemptId: activeAttemptId, endingAttemptId: attemptId) else { return }
        if let endingBuilder, let builder, builder !== endingBuilder { return }
        session = nil
        builder = nil
        activeAttemptId = ""
        if savingAttemptId == attemptId { savingAttemptId = "" }
    }

    func end(attemptId: String) {
        lock.lock()
        let id = attemptId.isEmpty ? activeAttemptId : attemptId
        if discardedAttemptIds.contains(id) {
            lock.unlock()
            discard(attemptId: id)
            return
        }
        guard !id.isEmpty else {
            session?.end()
            session = nil
            builder = nil
            savingAttemptId = ""
            activeAttemptId = ""
            lock.unlock()
            return
        }
        if !HealthDecision.shouldRecord(attemptId: id, alreadySaved: alreadySaved(id) ? [id] : []) {
            if HealthDecision.shouldClearActiveSession(activeAttemptId: activeAttemptId, endingAttemptId: id) {
                session?.end()
                clearIfEndingCurrent(attemptId: id, endingBuilder: builder)
            }
            lock.unlock()
            return
        }
        guard savingAttemptId != id else {
            if HealthDecision.shouldClearActiveSession(activeAttemptId: activeAttemptId, endingAttemptId: id) {
                session?.end()
            }
            lock.unlock()
            return
        }
        savingAttemptId = id
        let endingBuilder = self.builder
        let endingSession = self.session
        let endingCurrent = HealthDecision.shouldClearActiveSession(activeAttemptId: activeAttemptId, endingAttemptId: id)
        lock.unlock()
        if endingCurrent { endingSession?.end() }
        guard let endingBuilder else {
            lock.lock()
            clearIfEndingCurrent(attemptId: id, endingBuilder: nil)
            if savingAttemptId == id { savingAttemptId = "" }
            lock.unlock()
            return
        }
        endingBuilder.endCollection(withEnd: Date()) { [weak self] success, _ in
            guard let self else { return }
            guard success else {
                self.lock.lock()
                self.clearIfEndingCurrent(attemptId: id, endingBuilder: endingBuilder)
                if self.savingAttemptId == id { self.savingAttemptId = "" }
                self.lock.unlock()
                return
            }
            endingBuilder.addMetadata([self.attemptMetadataKey: id]) { _, _ in
                endingBuilder.finishWorkout { workout, _ in
                    if workout != nil {
                        self.markSaved(id)
                    }
                    self.lock.lock()
                    self.clearIfEndingCurrent(attemptId: id, endingBuilder: endingBuilder)
                    if self.savingAttemptId == id { self.savingAttemptId = "" }
                    self.lock.unlock()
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

    private func beginSession(activityType: HKWorkoutActivityType, attemptId: String) {
        lock.lock()
        if discardedAttemptIds.contains(attemptId) || authorizationAttemptId != attemptId {
            lock.unlock()
            return
        }
        lock.unlock()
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
            lock.lock()
            if discardedAttemptIds.contains(attemptId) || authorizationAttemptId != attemptId {
                lock.unlock()
                builder.discardWorkout()
                session.end()
                return
            }
            self.session = session
            self.builder = builder
            lock.unlock()
            session.startActivity(with: Date())
            builder.beginCollection(withStart: Date()) { _, _ in }
        } catch {
            // Metrics stay optional. Logging still works without HealthKit.
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {}

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        lock.lock()
        if session === workoutSession {
            session = nil
            builder = nil
            savingAttemptId = ""
            activeAttemptId = ""
        }
        lock.unlock()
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
