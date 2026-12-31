import XCTest
@testable import ONEFitnessWorkoutKit

final class ExerciseTitleSplitTests: XCTestCase {
    func testNameThatFitsStaysOnOneLine() {
        let lines = ExerciseTitleSplit.lines(
            name: "Flat bench press",
            equipment: [],
            fitsOneLine: true
        )
        XCTAssertEqual(lines, .init(first: "Flat bench press"))
    }

    func testDumbbellInclineKeepsTheModifierWithTheEquipment() {
        let lines = ExerciseTitleSplit.lines(
            name: "Dumbbell incline bench press",
            equipment: ["Dumbbell"],
            fitsOneLine: false
        )
        XCTAssertEqual(lines.first, "Dumbbell incline")
        XCTAssertEqual(lines.second, "Bench press")
    }

    func testDumbbellLateralRaiseSplitsAfterTheEquipment() {
        let lines = ExerciseTitleSplit.lines(
            name: "Dumbbell Lateral raise",
            equipment: ["Dumbbell"],
            fitsOneLine: false
        )
        XCTAssertEqual(lines.first, "Dumbbell")
        XCTAssertEqual(lines.second, "Lateral raise")
    }

    func testMachineShoulderPressSplitsAfterMachine() {
        let lines = ExerciseTitleSplit.lines(
            name: "Machine shoulder press",
            equipment: ["Machine"],
            fitsOneLine: false
        )
        XCTAssertEqual(lines.first, "Machine")
        XCTAssertEqual(lines.second, "Shoulder press")
    }

    func testEquipmentFieldIsUsedWhenTheNameHasNoLeadingEquipment() {
        let lines = ExerciseTitleSplit.lines(
            name: "Incline bench press",
            equipment: ["Dumbbell"],
            fitsOneLine: false
        )
        XCTAssertEqual(lines.first, "Dumbbell Incline")
        XCTAssertEqual(lines.second, "Bench press")
    }

    func testNameWithoutEquipmentSplitsAtTheBalancedWordBoundary() {
        let lines = ExerciseTitleSplit.lines(
            name: "Flat bench press",
            equipment: [],
            fitsOneLine: false
        )
        XCTAssertEqual(lines.first, "Flat bench")
        XCTAssertEqual(lines.second, "Press")
    }
}
