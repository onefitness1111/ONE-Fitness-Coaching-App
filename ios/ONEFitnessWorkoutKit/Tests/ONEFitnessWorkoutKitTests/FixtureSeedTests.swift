import XCTest
@testable import ONEFitnessWorkoutKit

final class FixtureSeedTests: XCTestCase {
    func testParsesProgramAndUsesFirstNameOnly() throws {
        let json = """
        {
          "firstName": "Alex",
          "name": "Alex Example",
          "nextDayId": "day-2",
          "savedPrograms": [{
            "id": "p1",
            "name": "Strength",
            "status": "active",
            "programDays": [
              {"id": "day-1", "title": "Day 1", "exercises": [{"id": "e1", "name": "Squat", "sets": 3, "reps": 5, "weight": "135"}]},
              {"id": "day-2", "title": "Day 2", "exercises": [
                {"id": "e2", "name": "Bench", "sets": 3, "reps": 8, "weight": "95", "supersetId": "ss"},
                {"id": "e3", "name": "Row", "sets": 3, "reps": 8, "weight": "75", "supersetId": "ss"}
              ]}
            ]
          }],
          "workoutLogs": [{
            "id": "log-1",
            "date": "2026-12-28",
            "programId": "p1",
            "programName": "Strength",
            "dayId": "day-2",
            "dayTitle": "Day 2",
            "exercises": [{"name": "Bench", "exerciseId": "e2", "sets": [{"setNum": 1, "completedReps": 8, "completedWeight": 95, "completed": true}]}]
          }]
        }
        """.data(using: .utf8)!
        let seed = try FixtureSeed.parse(json)
        XCTAssertEqual(seed.firstName, "Alex")
        XCTAssertEqual(seed.nextDay()?.id, "day-2")
        XCTAssertEqual(seed.nextDay()?.exercises.count, 2)
        XCTAssertEqual(seed.nextDay()?.exercises[0].supersetId, "ss")
        XCTAssertEqual(seed.history.first?.exercises.first?.sets.first?.completedWeight, 95)
    }

    func testParsesSingularProgramExport() throws {
        let json = """
        {
          "client": {"firstName": "Alex"},
          "program": {
            "id": "p1",
            "name": "Alex Strength",
            "nameRedacted": "Strength",
            "status": "active",
            "programDays": [
              {"id": "day-2", "title": "Push", "kind": "committed", "exercises": [
                {"id": "e2", "name": "Barbell flat bench press", "sets": 3, "reps": 8, "weight": "", "supersetId": "ss"}
              ]}
            ]
          },
          "nextWorkout": {"dayId": "day-2", "title": "Push"},
          "workoutLogs": []
        }
        """.data(using: .utf8)!
        let seed = try FixtureSeed.parse(json)
        XCTAssertEqual(seed.firstName, "Alex")
        XCTAssertEqual(seed.programs.first?.name, "Strength")
        XCTAssertEqual(seed.nextDay()?.id, "day-2")
        XCTAssertNil(seed.nextDay()?.exercises.first?.weight)
        XCTAssertEqual(WorkoutRules.logKind(seed.nextDay()!.exercises.first!), .strength)
    }

    func testParsesLibraryEquipmentAndBoxingClock() throws {
        let json = """
        {
          "client": {"firstName": "Alex"},
          "program": {
            "id": "p1",
            "nameRedacted": "Strength",
            "status": "active",
            "programDays": [
              {"id": "box", "title": "Boxing", "boxing": {"totalRounds": 15, "roundSeconds": 150, "breakSeconds": 90},
               "exercises": [{"id": "d1", "name": "Combos", "boxingDrill": true, "rounds": 1}]},
              {"id": "push", "title": "Push", "exercises": [
                {"id": "e1", "name": "Barbell flat bench press", "sets": 4, "reps": 8, "weight": "",
                 "details": {"library": {"equipment": ["Barbell", "Bench"]}}}
              ]}
            ]
          },
          "nextWorkout": {"dayId": "push"},
          "workoutLogs": []
        }
        """.data(using: .utf8)!
        let seed = try FixtureSeed.parse(json)
        let boxing = seed.programs.first?.programDays.first
        XCTAssertEqual(boxing?.boxing?.totalRounds, 15)
        XCTAssertEqual(boxing?.boxing?.roundSeconds, 150)
        XCTAssertEqual(boxing?.boxing?.breakSeconds, 90)
        let bench = seed.nextDay()?.exercises.first
        XCTAssertEqual(bench?.equipment, ["Barbell", "Bench"])
        XCTAssertEqual(WorkoutRules.logKind(bench!), .strength)
    }
}
