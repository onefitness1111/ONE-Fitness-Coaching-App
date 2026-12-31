import XCTest
@testable import ONEFitnessWorkoutKit

final class V1WatchRepairTests: XCTestCase {
    func testSupersetPreviewUsesThePartnerForLabelsAndPlaceholders() {
        var engine = SessionEngine()
        let a = ExercisePrescription(id: "a", name: "Bench", sets: 3, reps: 8, supersetId: "A")
        let b = ExercisePrescription(id: "b", name: "Fly", sets: 2, reps: 12, weight: "20", supersetId: "A")
        let day = ProgramDay(id: "push", title: "Push", exercises: [a, b])
        engine.start(
            program: SavedProgram(id: "p", name: "P", status: "active", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "att", clientId: "client", programId: "p", dayId: "push"),
            history: [],
            clientId: "client"
        )
        engine.setCrownPreview(true)
        XCTAssertEqual(engine.displayedExercise?.name, "Fly")
        XCTAssertEqual(engine.displayedExerciseIndex, 1)
        XCTAssertEqual(engine.supersetLabel, "SUPERSET · B of B")
        XCTAssertEqual(engine.placeholderReps(), 12)
        engine.focusDisplayedExercise()
        XCTAssertEqual(engine.currentExercise?.name, "Fly")
    }

    func testUnilateralOtherSideKeepsTheFirstSideTime() {
        var engine = SessionEngine()
        let exercise = ExercisePrescription(id: "carry", name: "Carry", sets: 1, reps: 0, time: "30s", laterality: "unilateral")
        let day = ProgramDay(id: "day", title: "Day", exercises: [exercise])
        engine.start(
            program: SavedProgram(id: "p", name: "P", status: "active", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "att", clientId: "client", programId: "p", dayId: "push"),
            history: [],
            clientId: "client"
        )
        engine.editTime("0:30")
        engine.editWeightLbs(40)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.currentDraft().time, "0:30")
    }

    func testProgramRefreshDoesNotStartAPendingWorkoutDuringAnActiveSession() {
        let runtime = WatchRuntime(
            storage: MemoryStorage(),
            backend: RepairBackend(),
            health: MemoryHealthRecorder(),
            token: { "token" }
        )
        runtime.applyAuth(clientId: "client", accessToken: "token")
        let day = ProgramDay(id: "push", title: "Push", exercises: [
            ExercisePrescription(id: "bench", name: "Bench", sets: 1, reps: 8)
        ])
        let program = SavedProgram(id: "p", name: "P", status: "active", programDays: [day])
        runtime.programs = [program]
        runtime.start(program: program, day: day, attemptId: "live")
        runtime.applyRemoteStart(programId: "missing", dayId: "day", attemptId: "other", senderClientId: "client")
        runtime.applyPrograms([program], history: [])
        XCTAssertEqual(runtime.engine.attempt?.id, "live")
        XCTAssertEqual(runtime.engine.phase, .active)
    }
}

private final class RepairBackend: WatchBackend, @unchecked Sendable {
    func upsert(op: OutboxOp, accessToken: String, includeAttempt: Bool) async throws -> [String: Any]? { nil }
    func appendWorkoutLog(clientId: String, entry: WorkoutLogEntry, accessToken: String) async throws {}
    func loadLiveSets(clientId: String, dayId: String, programId: String, date: String, accessToken: String) async throws -> [[String: Any]] { [] }
}
