import AppKit
import ApplicationServices
import CoreGraphics

/// Stage Manager shrinks windows into its own strip and fights any window manager, so OneStage
/// doesn't run while it is on.
enum StageManager {
    private static var domain: CFString { "com.apple.WindowManager" as CFString }

    static var isEnabled: Bool {
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue("GloballyEnabled" as CFString, domain) as? Bool) ?? false
    }

    /// Opens Desktop & Dock settings, where Stage Manager is switched.
    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!)
    }

    // TODO: "Turn off for me". Unverified whether writing GloballyEnabled=false takes effect
    // without restarting WindowManager — check (with the user's OK) before offering it.
}

/// The two grants OneStage needs (macOS 27.3 model, see spikes/FINDINGS.md §1).
enum Permissions {
    /// Value of `kAXTrustedCheckOptionPrompt`, which Swift 6 imports as a mutable global.
    private static let promptKey = "AXTrustedCheckOptionPrompt"
    /// Control of all apps ("System & App Protection Override" › Bypass System Protections).
    /// `AXIsProcessTrusted()` is not enough: it is true when even one app is allowed.
    static var canControlAllApps: Bool {
        AXIsProcessTrustedWithOptions([
            Self.promptKey: false,
            kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications,
        ] as CFDictionary)
    }

    /// Whether control of one app is allowed (the user may have chosen "Choose Apps").
    static func canControl(bundleID: String) -> Bool {
        AXIsProcessTrustedWithOptions([
            Self.promptKey: false,
            kAXTrustedCheckOptionTargetBundleIdentifier as String: bundleID,
        ] as CFDictionary)
    }

    /// True if at least one app is allowed: good enough to start, tiles of disallowed apps are skipped.
    static var canControlSomeApps: Bool { AXIsProcessTrusted() }

    static var canCaptureScreen: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system Screen Recording prompt (the control permission has no prompt on 27.3).
    static func requestScreenCapture() { _ = CGRequestScreenCaptureAccess() }

    /// Opens Privacy & Security; no deep link to "System & App Protection Override" is known yet.
    static func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
    }

    /// Grants are only picked up by a fresh process, so restart.
    @MainActor static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.5; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}

/// Which gate, if any, blocks OneStage from running.
enum GateState: Equatable {
    case stageManagerOn
    case needsPermissions(control: Bool, screen: Bool)
    /// Other window managers are running; the user may carry on (`OtherWindowManagers.ignored`).
    case otherManagers([String])
    case ready

    static func current() -> GateState {
        if StageManager.isEnabled { return .stageManagerOn }
        let control = Permissions.canControlSomeApps, screen = Permissions.canCaptureScreen
        guard control && screen else { return .needsPermissions(control: control, screen: screen) }
        let others = OtherWindowManagers.running()
        return others.isEmpty ? .ready : .otherManagers(others)
    }
}
