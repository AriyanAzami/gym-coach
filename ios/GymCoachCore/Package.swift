// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GymCoachCore",
    platforms: [.iOS(.v18), .watchOS(.v11), .macOS(.v15)],
    products: [
        .library(name: "GymCoachCore", targets: ["GymCoachCore"]),
    ],
    targets: [
        .target(name: "GymCoachCore"),
        .testTarget(name: "GymCoachCoreTests", dependencies: ["GymCoachCore"]),
    ]
)
