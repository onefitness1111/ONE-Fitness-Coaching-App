import XCTest
@testable import ONEFitnessWorkoutKit

final class SetPerformanceToneTests: XCTestCase {
    func testWeightBandsAroundAThirtyFivePoundSuggestion() {
        XCTAssertEqual(SetPerformanceColor.weightTone(enteredLbs: 15, suggestedLbs: 35, confirmed: true), .red)
        XCTAssertEqual(SetPerformanceColor.weightTone(enteredLbs: 16, suggestedLbs: 35, confirmed: true), .yellow)
        XCTAssertEqual(SetPerformanceColor.weightTone(enteredLbs: 34, suggestedLbs: 35, confirmed: true), .yellow)
        XCTAssertEqual(SetPerformanceColor.weightTone(enteredLbs: 35, suggestedLbs: 35, confirmed: true), .green)
        XCTAssertEqual(SetPerformanceColor.weightTone(enteredLbs: 40, suggestedLbs: 35, confirmed: true), .doubleGreen)
    }

    func testUnconfirmedWeightStaysUncolored() {
        XCTAssertEqual(SetPerformanceColor.weightTone(enteredLbs: 40, suggestedLbs: 35, confirmed: false), .none)
    }

    func testAssistBandsInvertTheWeightColors() {
        XCTAssertEqual(SetPerformanceColor.assistTone(enteredLbs: 55, suggestedLbs: 35, confirmed: true), .red)
        XCTAssertEqual(SetPerformanceColor.assistTone(enteredLbs: 54, suggestedLbs: 35, confirmed: true), .yellow)
        XCTAssertEqual(SetPerformanceColor.assistTone(enteredLbs: 36, suggestedLbs: 35, confirmed: true), .yellow)
        XCTAssertEqual(SetPerformanceColor.assistTone(enteredLbs: 35, suggestedLbs: 35, confirmed: true), .green)
        XCTAssertEqual(SetPerformanceColor.assistTone(enteredLbs: 20, suggestedLbs: 35, confirmed: true), .doubleGreen)
        XCTAssertEqual(SetPerformanceColor.assistTone(enteredLbs: 0, suggestedLbs: 0, confirmed: true), .green)
        XCTAssertEqual(SetPerformanceColor.assistTone(enteredLbs: 0, suggestedLbs: 35, confirmed: true), .doubleGreen)
        XCTAssertEqual(SetPerformanceColor.assistTone(enteredLbs: 20, suggestedLbs: 0, confirmed: true), .red)
        XCTAssertEqual(SetPerformanceColor.weightTone(enteredLbs: 15, suggestedLbs: 35, confirmed: true), .red)
    }

    func testRepsUseTheSuggestionWithoutARedBand() {
        XCTAssertEqual(SetPerformanceColor.repsTone(entered: 9, suggested: 10, confirmed: true), .yellow)
        XCTAssertEqual(SetPerformanceColor.repsTone(entered: 10, suggested: 10, confirmed: true), .green)
        XCTAssertEqual(SetPerformanceColor.repsTone(entered: 12, suggested: 10, confirmed: true), .doubleGreen)
        XCTAssertEqual(SetPerformanceColor.repsTone(entered: 12, suggested: 10, confirmed: false), .none)
    }
}
