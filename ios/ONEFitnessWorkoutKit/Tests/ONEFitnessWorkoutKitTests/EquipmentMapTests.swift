import XCTest
@testable import ONEFitnessWorkoutKit

final class EquipmentMapTests: XCTestCase {
    func testLibraryEquipmentWinsForBenchPress() {
        XCTAssertEqual(
            EquipmentMap.icons(equipment: ["Barbell", "Bench"], name: "Barbell flat bench press"),
            [.barbell, .bench]
        )
        XCTAssertEqual(
            EquipmentMap.icons(equipment: ["Dumbbell", "Bench"], name: "Dumbbell incline bench press"),
            [.dumbbell, .bench]
        )
    }

    func testCableAndMachineLibraryNames() {
        XCTAssertEqual(
            EquipmentMap.icons(equipment: ["Cable Machine"], name: "Cable lateral raise"),
            [.cableMachine]
        )
        XCTAssertEqual(
            EquipmentMap.icons(equipment: ["Plate-Loaded Machine"], name: "Machine shoulder press"),
            [.machine]
        )
        XCTAssertEqual(
            EquipmentMap.icons(equipment: ["EZ Bar"], name: "EZ-bar curl"),
            [.ezBar]
        )
        XCTAssertEqual(
            EquipmentMap.icons(equipment: ["Barbell", "Squat Rack"], name: "Barbell back squat"),
            [.barbell, .squatRack]
        )
        XCTAssertEqual(
            EquipmentMap.icons(equipment: ["Mat"], name: "Front plank"),
            [.mat]
        )
    }

    func testNameInferenceWhenLibraryEquipmentIsMissing() {
        XCTAssertEqual(
            EquipmentMap.icons(equipment: [], name: "Cable lateral raise"),
            [.cableMachine]
        )
        XCTAssertEqual(
            EquipmentMap.icons(equipment: [], name: "Dumbbell bench press"),
            [.dumbbell, .bench]
        )
        XCTAssertEqual(
            EquipmentMap.icons(equipment: [], name: "Barbell bent-over row"),
            [.barbell]
        )
        XCTAssertEqual(
            EquipmentMap.icons(equipment: [], name: "Elevated Bulgarian split squat"),
            [.dumbbell, .bench, .step]
        )
    }

    func testElevatedNameAddsStepWhenLibraryOmitsIt() {
        XCTAssertEqual(
            EquipmentMap.icons(equipment: ["Dumbbell", "Bench"], name: "Elevated Bulgarian split squat"),
            [.dumbbell, .bench, .step]
        )
    }

    func testUnknownEquipmentShowsNoWrongIcon() {
        XCTAssertEqual(
            EquipmentMap.icons(equipment: ["Mystery gadget"], name: "Unknown drill"),
            []
        )
        XCTAssertNil(EquipmentMap.icon(forEquipment: "Mystery gadget"))
    }

    func testBarbellRowIsNotACardioRower() {
        XCTAssertEqual(
            EquipmentMap.icons(equipment: ["Barbell"], name: "Barbell bent-over row"),
            [.barbell]
        )
        XCTAssertFalse(
            EquipmentMap.icons(equipment: [], name: "Barbell bent-over row").contains(.rower)
        )
    }

    func testBenchPressPrimaryIconIsTheBarbell() {
        XCTAssertEqual(
            EquipmentMap.primaryIcon(equipment: ["Barbell", "Bench"], name: "Barbell flat bench press"),
            .barbell
        )
    }

    func testBoxingDrillUsesBoxingIcon() {
        XCTAssertEqual(
            EquipmentMap.icons(equipment: [], name: "Single Arm", boxingDrill: true),
            [.boxing]
        )
    }
}
