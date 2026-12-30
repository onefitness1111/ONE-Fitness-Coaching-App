// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ONEFitnessWorkoutKit",
    platforms: [
        .iOS(.v15),
        .watchOS(.v10),
        .macOS(.v13),
    ],
    products: [
        .library(name: "ONEFitnessWorkoutKit", targets: ["ONEFitnessWorkoutKit"]),
    ],
    targets: [
        .target(name: "ONEFitnessWorkoutKit"),
        .testTarget(
            name: "ONEFitnessWorkoutKitTests",
            dependencies: ["ONEFitnessWorkoutKit"]
        ),
    ]
)
