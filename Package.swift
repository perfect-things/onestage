// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "onewindow",
    // 27.3: the per-app Accessibility check (kAXTrustedCheckOptionTargetBundleIdentifier) and the
    // "System & App Protection Override" permission model start there.
    platforms: [.macOS("27.3")],
    targets: [
        // Everything but the entry point, so tests can import it.
        .target(name: "OneWindowCore", path: "Sources/OneWindowCore"),
        .executableTarget(name: "OneWindow", dependencies: ["OneWindowCore"], path: "Sources/OneWindow"),
        .testTarget(name: "OneWindowCoreTests", dependencies: ["OneWindowCore"], path: "Tests/OneWindowCoreTests"),
    ]
)
