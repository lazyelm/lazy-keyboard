// swift-tools-version:5.9
// Lets CI run the typing-engine tests with `swift test` (no simulator needed).
// The app itself is built from project.yml via XcodeGen.
import PackageDescription

let package = Package(
    name: "LazyKeyboardCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "LazyKeyboardCore", targets: ["LazyKeyboardCore"])],
    targets: [
        .target(name: "LazyKeyboardCore", path: "Core"),
        .testTarget(name: "CoreTests", dependencies: ["LazyKeyboardCore"], path: "Tests/CoreTests"),
    ]
)
