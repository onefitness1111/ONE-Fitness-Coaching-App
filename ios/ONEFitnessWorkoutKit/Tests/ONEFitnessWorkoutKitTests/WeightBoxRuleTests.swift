import XCTest
@testable import ONEFitnessWorkoutKit

final class WeightBoxRuleTests: XCTestCase {
    private func prescription(
        _ name: String,
        id: String? = nil,
        equipment: [String] = [],
        weight: String? = nil,
        time: String? = nil,
        distance: String? = nil
    ) -> ExercisePrescription {
        ExercisePrescription(
            id: id ?? name,
            name: name,
            exerciseId: id,
            sets: 3,
            reps: 10,
            weight: weight,
            time: time,
            distance: distance,
            equipment: equipment
        )
    }

    func testRequiredCoachChrisCases() {
        let cases: [(String, [String], Bool)] = [
            ("Low-foot leg press", ["Leg Press Machine"], true),
            ("Neutral-grip lat pulldown", ["Cable Machine"], true),
            ("Goblet squat", ["Kettlebell"], true),
            ("Sled push", ["Sled"], true),
            ("Sled walk-out", ["Sled"], true),
            ("Assisted pull-up", ["Assisted Pull-Up Machine"], false),
            ("Walking lunge", ["Dumbbell"], false),
            ("Dumbbell walking lunge", ["Dumbbell"], true),
            ("Cable crunch", ["Cable Machine"], true),
            ("Plank", ["Mat", "Bodyweight"], false),
            ("Weighted plank", ["Mat", "Weight Plate"], true),
            ("Air squat", ["Bodyweight"], false),
            ("Stair climber", ["Stair Climber"], false),
            ("Chin-up", ["Pull-up Bar"], true),
            ("Assisted chin-up", ["Assisted Pull-Up Machine"], false),
            ("Pull-up", ["Pull-up Bar"], true),
            ("Assisted pull-up", ["Assisted Pull-Up Machine"], false),
            ("Assisted dip", ["Assisted Pull-Up Machine"], false),
            ("Bench dip", ["Bodyweight", "Bench"], false),
        ]
        for (name, equipment, expected) in cases {
            let exercise = prescription(name, equipment: equipment)
            XCTAssertEqual(
                WeightBoxRule.showsWeightBox(exercise),
                expected,
                name
            )
            XCTAssertEqual(
                WorkoutRules.isWeightedMovement(exercise),
                expected,
                name
            )
        }
    }

    func testLowFootLegPressWithoutLibraryEquipmentStillShowsWhenUnsure() {
        // Saved programs carry no equipment. The name has no load word, so
        // the unsure default still shows the box.
        let bare = prescription("Low-foot leg press")
        XCTAssertEqual(WorkoutRules.logKind(bare), .strength)
        XCTAssertTrue(WeightBoxRule.showsWeightBox(bare))
    }

    func testAirIsAWholeWordAndDoesNotMatchStairClimber() {
        XCTAssertTrue(WeightBoxRule.isAirMovement("Air squat"))
        XCTAssertFalse(WeightBoxRule.isAirMovement("Stair climber"))
        XCTAssertFalse(WeightBoxRule.showsWeightBox(name: "Stair climber", equipment: ["Stair Climber"]))
        XCTAssertFalse(
            WeightBoxRule.showsWeightBox(
                name: "Steady stair climber",
                equipment: ["Stair Climber"],
                prescribedWeight: "7+"
            )
        )
    }

    func testSledPushKeepsDistanceKindAndNeedsWeight() {
        let sled = prescription("Sled push", equipment: ["Sled"], distance: "20")
        XCTAssertTrue(WorkoutRules.isWeightedMovement(sled))
        XCTAssertTrue(WorkoutRules.requiresWeight(sled))
        XCTAssertEqual(WorkoutRules.logKind(sled), .distance)
        XCTAssertFalse(
            WorkoutRules.setIsValidCompletion(
                kind: .distance, reps: nil, weight: nil, time: nil, distance: "20", requiresWeight: true
            )
        )
        XCTAssertTrue(
            WorkoutRules.setIsValidCompletion(
                kind: .distance, reps: nil, weight: 90, time: nil, distance: "20", requiresWeight: true
            )
        )
    }

    func testFarmerCarryShowsTimeAndWeightAndSyncsCanonicalPounds() {
        let carry = prescription("Farmer carry", id: "ex-farmer-carry", equipment: ["Dumbbell"], time: "40s")
        XCTAssertTrue(WorkoutRules.isWeightedMovement(carry))
        XCTAssertTrue(WorkoutRules.requiresWeight(carry))
        XCTAssertEqual(WorkoutRules.logKind(carry), .timed)
        XCTAssertFalse(
            WorkoutRules.setIsValidCompletion(
                kind: .timed, reps: nil, weight: nil, time: "0:40", distance: nil, requiresWeight: true
            )
        )

        let engine = SessionEngine()
        let day = ProgramDay(id: "carry", title: "Carry", exercises: [carry])
        engine.start(
            program: SavedProgram(id: "p", name: "P", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "a", clientId: "c", programId: "p", dayId: "carry"),
            history: [],
            clientId: "c"
        )
        engine.editTime("0:40")
        XCTAssertFalse(engine.logSet())
        engine.editWeightLbs(50)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.logged[carry.id]?[1]?.completedWeight, 50)
        XCTAssertEqual(engine.logged[carry.id]?[1]?.completedTime, "0:40")
        XCTAssertTrue(engine.pendingOps.contains(where: { $0.field == "weight" && $0.value == 50 }))
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 50, unit: .lbs), "50")
    }

    func testSuitcaseCarryAlsoRequiresWeight() {
        let carry = prescription("Suitcase carry", equipment: ["Dumbbell"], time: "40s")
        XCTAssertTrue(WorkoutRules.requiresWeight(carry))
        XCTAssertEqual(WorkoutRules.logKind(carry), .timed)
    }

    func testPlankKeepsTimedLayout() {
        let plank = prescription("Plank", equipment: ["Mat"], time: "40s")
        XCTAssertEqual(WorkoutRules.logKind(plank), .timed)
        XCTAssertFalse(WeightBoxRule.showsWeightBox(plank))
    }

    func testStrengthCompletionNeedsWeightAndBodyweightDoesNot() {
        XCTAssertFalse(
            WorkoutRules.setIsValidCompletion(kind: .strength, reps: 10, weight: nil, time: nil, distance: nil)
        )
        XCTAssertTrue(
            WorkoutRules.setIsValidCompletion(kind: .strength, reps: 10, weight: 180, time: nil, distance: nil)
        )
        XCTAssertTrue(
            WorkoutRules.setIsValidCompletion(kind: .bodyweight, reps: 10, weight: nil, time: nil, distance: nil)
        )
        let press = prescription("Low-foot leg press", equipment: ["Leg Press Machine"])
        XCTAssertEqual(WorkoutRules.logKind(press), .strength)
        let chin = prescription("Chin-up", equipment: ["Pull-up Bar"])
        XCTAssertEqual(WorkoutRules.logKind(chin), .strength)
        let pull = prescription("Pull-up", equipment: ["Pull-up Bar"])
        XCTAssertEqual(WorkoutRules.logKind(pull), .strength)
        let assistedChin = prescription("Assisted chin-up", equipment: ["Assisted Pull-Up Machine"])
        XCTAssertEqual(WorkoutRules.logKind(assistedChin), .bodyweight)
        XCTAssertTrue(WorkoutRules.showsAssistBox(assistedChin))
        XCTAssertFalse(WorkoutRules.requiresWeight(assistedChin))
        let assistedPull = prescription("Assisted pull-up", equipment: ["Assisted Pull-Up Machine"])
        XCTAssertTrue(WorkoutRules.showsAssistBox(assistedPull))
        let assistedDip = prescription("Assisted dip", equipment: ["Assisted Pull-Up Machine"])
        XCTAssertFalse(WorkoutRules.showsAssistBox(assistedDip))
        XCTAssertFalse(WorkoutRules.showsLoadInput(assistedDip))
        XCTAssertEqual(WorkoutRules.logKind(assistedDip), .bodyweight)
        let benchDip = prescription("Bench dip", equipment: ["Bodyweight", "Bench"])
        XCTAssertEqual(WorkoutRules.logKind(benchDip), .bodyweight)
    }

    func testGhostWeightAndToneStillUseCanonicalPounds() {
        let engine = SessionEngine()
        let press = prescription("Low-foot leg press", id: "ex-low-foot-leg-press", equipment: ["Leg Press Machine"])
        let day = ProgramDay(id: "legs", title: "Legs", exercises: [press])
        engine.start(
            program: SavedProgram(id: "p", name: "P", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "a", clientId: "c", programId: "p", dayId: "legs"),
            history: [
                WorkoutLogEntry(
                    id: "log-1",
                    date: "2026-12-28",
                    programId: "p",
                    programName: "P",
                    dayId: "legs",
                    dayTitle: "Legs",
                    exercises: [
                        LoggedExercise(
                            name: "Low-foot leg press",
                            exerciseId: "ex-low-foot-leg-press",
                            sets: [LoggedSet(setNum: 1, targetReps: 10, completedReps: 10, completedWeight: 180, completed: true)]
                        ),
                    ]
                ),
            ],
            clientId: "c"
        )
        XCTAssertEqual(engine.placeholderWeightLbs(), 180)
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 180, unit: .lbs), "180")
        XCTAssertEqual(
            SetPerformanceColor.weightTone(enteredLbs: 180, suggestedLbs: 180, confirmed: true),
            .green
        )
        engine.editReps(10)
        XCTAssertFalse(engine.logSet())
        engine.editWeightLbs(180)
        XCTAssertTrue(engine.logSet())
    }

    func testLibraryMatchPrefersIdThenName() {
        let library = ExerciseLibrary(exercises: [
            LibraryExercise(id: "ex-low-foot-leg-press", name: "Low-foot leg press", equipment: ["Leg Press Machine"]),
            LibraryExercise(id: "ex-goblet-squat", name: "Goblet squat", equipment: ["Kettlebell"]),
        ])
        let byId = library.applying(to: prescription("Something else", id: "ex-low-foot-leg-press"))
        XCTAssertEqual(byId.equipment, ["Leg Press Machine"])
        let byName = library.applying(to: prescription("Goblet squat"))
        XCTAssertEqual(byName.equipment, ["Kettlebell"])
        XCTAssertEqual(byName.exerciseId, "ex-goblet-squat")
    }

    func testLibraryCacheRoundTrip() {
        let storage = MemoryStorage()
        let vault = AccountVault(storage: storage)
        let library = ExerciseLibrary(exercises: [
            LibraryExercise(id: "ex-low-foot-leg-press", name: "Low-foot leg press", equipment: ["Leg Press Machine"]),
        ])
        vault.saveLibrary(library)
        XCTAssertEqual(vault.loadLibrary(), library)
        let applied = vault.loadLibrary().applying(to: prescription("Low-foot leg press", id: "ex-low-foot-leg-press"))
        XCTAssertEqual(WorkoutRules.logKind(applied), .strength)
    }

    func testParseReadsEquipmentIdsFromLibraryRows() {
        let library = ExerciseLibrary.parse(rows: [
            [
                "id": "ex-low-foot-leg-press",
                "data": [
                    "id": "ex-low-foot-leg-press",
                    "name": "Low-foot leg press",
                    "equipmentIds": ["Leg Press Machine"],
                ],
            ],
        ])
        XCTAssertEqual(library.exercises.first?.equipment, ["Leg Press Machine"])
    }

    func testZeroAssistCompletesAndSyncsCanonicalPounds() {
        let exercise = prescription("Assisted pull-up", id: "ex-assisted-pull-up", equipment: ["Assisted Pull-Up Machine"], weight: "40")
        XCTAssertTrue(WorkoutRules.showsAssistBox(exercise))
        XCTAssertFalse(
            WorkoutRules.setIsValidCompletion(
                kind: .bodyweight, reps: 8, weight: nil, time: nil, distance: nil, requiresAssist: true
            )
        )
        XCTAssertTrue(
            WorkoutRules.setIsValidCompletion(
                kind: .bodyweight, reps: 8, weight: 0, time: nil, distance: nil, requiresAssist: true
            )
        )

        let engine = SessionEngine()
        let day = ProgramDay(id: "pull", title: "Pull", exercises: [exercise])
        engine.start(
            program: SavedProgram(id: "p", name: "P", programDays: [day]),
            day: day,
            attempt: WorkoutAttempt(id: "a", clientId: "c", programId: "p", dayId: "pull"),
            history: [
                WorkoutLogEntry(
                    id: "log-assist",
                    date: "2026-12-28",
                    programId: "p",
                    programName: "P",
                    dayId: "pull",
                    dayTitle: "Pull",
                    exercises: [
                        LoggedExercise(
                            name: "Assisted pull-up",
                            exerciseId: "ex-assisted-pull-up",
                            sets: [LoggedSet(setNum: 1, targetReps: 8, completedReps: 8, completedWeight: 0, completed: true)]
                        ),
                    ]
                ),
            ],
            clientId: "c"
        )
        XCTAssertEqual(engine.placeholderWeightLbs(), 0)
        engine.editReps(8)
        XCTAssertFalse(engine.logSet())
        engine.editWeightLbs(0)
        XCTAssertTrue(engine.logSet())
        XCTAssertEqual(engine.logged[exercise.id]?[1]?.completedWeight, 0)
        XCTAssertTrue(engine.pendingOps.contains(where: { $0.field == "weight" && $0.value == 0 }))
        XCTAssertEqual(WorkoutRules.displayLoggedWeight(totalLbs: 0, unit: .lbs), "0")
    }

    func testAmbiguousDefaultsStayInOneList() {
        XCTAssertTrue(WeightBoxRule.ambiguousDefaults.contains(where: { $0.match == "back extension" && $0.showsWeightBox }))
        XCTAssertTrue(WeightBoxRule.ambiguousDefaults.contains(where: { $0.match == "battle rope" && !$0.showsWeightBox }))
        XCTAssertTrue(WeightBoxRule.showsWeightBox(name: "Hip Thrust", equipment: ["Hip Thrust Bench"]))
        XCTAssertTrue(WeightBoxRule.showsWeightBox(name: "Glute bridge", equipment: ["Mat"]))
        XCTAssertTrue(WeightBoxRule.showsWeightBox(name: "Reverse lunge", equipment: ["Dumbbell"]))
        XCTAssertTrue(WeightBoxRule.showsWeightBox(name: "Lateral lunge", equipment: ["Dumbbell"]))
        XCTAssertTrue(WeightBoxRule.showsWeightBox(name: "Step-Up", equipment: ["Box", "Dumbbell"]))
        XCTAssertTrue(WeightBoxRule.showsWeightBox(name: "Calf Raise", equipment: ["Dumbbell", "Bodyweight"]))
        XCTAssertFalse(WeightBoxRule.showsWeightBox(name: "Band Pull-Apart", equipment: ["Resistance Band"]))
        XCTAssertFalse(WeightBoxRule.showsWeightBox(name: "Battle rope slams", equipment: ["Battle Ropes"]))
        XCTAssertTrue(WeightBoxRule.showsWeightBox(name: "Weighted back extension", equipment: ["Back Extension Bench"]))
        XCTAssertTrue(WeightBoxRule.showsWeightBox(name: "45-degree back extension", equipment: ["Back Extension Bench"]))
    }
}
