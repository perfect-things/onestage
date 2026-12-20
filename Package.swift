// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "onestage",
    // 27.3: the per-app Accessibility check (kAXTrustedCheckOptionTargetBundleIdentifier) and the
    // "System & App Protection Override" permission model start there.
    platforms: [.macOS("27.3")],
    targets: [
        // Everything but the entry point, so tests can import it.
        .target(name: "OneStageCore", path: "Sources/OneStageCore"),
        .executableTarget(name: "OneStage", dependencies: ["OneStageCore"], path: "Sources/OneStage"),
        .testTarget(name: "OneStageCoreTests", dependencies: ["OneStageCore"], path: "Tests/OneStageCoreTests"),
    ]
)
