import XCTest
@testable import ONEFitnessWorkoutKit

final class MergeVectorTests: XCTestCase {
    func testSharedMergeVectors() throws {
        let url = vectorURL()
        let data = try Data(contentsOf: url)
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let cases = root?["cases"] as? [[String: Any]] ?? []
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let name = item["name"] as? String ?? ""
            let older = item["older"] as? [String: Any]
            let newer = item["newer"] as? [String: Any]
            let expect = item["expect"] as? [String: Any] ?? [:]
            let merged = WatchLogMerge.mergeSet(older: older, newer: newer) ?? [:]
            for (key, value) in expect {
                if key == "clearedFields" {
                    let got = Set((merged["clearedFields"] as? [String]) ?? [])
                    let want = Set((value as? [String]) ?? [])
                    XCTAssertEqual(got, want, name)
                    continue
                }
                if value is NSNull {
                    XCTAssertTrue(merged[key] == nil || merged[key] is NSNull, "\(name) \(key)")
                } else if let number = value as? NSNumber {
                    let got = merged[key] as? NSNumber
                    XCTAssertEqual(got?.doubleValue, number.doubleValue, "\(name) \(key)")
                } else {
                    XCTAssertEqual("\(merged[key] ?? "")", "\(value)", "\(name) \(key)")
                }
            }
        }
    }

    func testPauseResumeAndWallClockRestSurviveASimulatedWristDown() {
        var engine = SessionEngine()
        let exercise = ExercisePrescription(id: "bench", name: "Bench", sets: 2, reps: 8, rest: "2m")
        let day = ProgramDay(id: "push", title: "Push", exercises: [exercise])
        let program = SavedProgram(id: "prog", name: "P", programDays: [day])
        engine.start(program: program, day: day, attempt: WorkoutAttempt(id: "a", clientId: "c", programId: "prog", dayId: "push"), history: [], clientId: "c")
        engine.editReps(8)
        engine.editWeightLbs(135)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.restRemaining, 120)
        engine.pause()
        XCTAssertEqual(engine.phase, .paused)
        engine.resume()
        XCTAssertEqual(engine.phase, .active)
        let later = Date().addingTimeInterval(30)
        engine.tick(now: later)
        XCTAssertLessThanOrEqual(engine.restRemaining ?? 999, 90)
        let snap = engine.snapshot()
        var restored = SessionEngine()
        restored.restore(snap)
        XCTAssertEqual(restored.attempt?.id, "a")
        XCTAssertEqual(restored.logged["bench"]?[1]?.completedReps, 8)
    }

    func testBoxingSkipBreakDoesNotAddARound() {
        var session = BoxingSession(clock: BoxingDayClock(totalRounds: 15, roundSeconds: 150, breakSeconds: 90))
        session.start()
        session.completeCurrentRound()
        session.skipBreak()
        XCTAssertEqual(session.finishedRounds, 1)
        session.skipWorkWithoutCounting()
        XCTAssertEqual(session.finishedRounds, 1)
        session.phase = "done"
        let before = session.finishedRounds
        session.completeCurrentRound()
        XCTAssertEqual(session.finishedRounds, before)
    }

    private func vectorURL() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 {
            url.deleteLastPathComponent()
            let candidate = url.appendingPathComponent("test/watch_merge_vectors.json")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return url.appendingPathComponent("test/watch_merge_vectors.json")
    }
}
