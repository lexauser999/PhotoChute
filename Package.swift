// swift-tools-version:5.9
// Only used to run the unit tests quickly with `swift test`. The app itself is built from project.yml.
import PackageDescription

let package = Package(
    name: "ReviewCore",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "ReviewCore", path: "Sources/Core"),
        .testTarget(name: "ReviewCoreTests", dependencies: ["ReviewCore"], path: "Tests/ReviewCoreTests", exclude: ["Media"]),
    ]
)
