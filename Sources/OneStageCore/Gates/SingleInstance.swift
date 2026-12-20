import AppKit

/// Two copies (`open -n`, or a Homebrew install beside a build) would fight over the same windows,
/// so a second copy hands over to the first and quits.
@MainActor
enum SingleInstance {
    /// Posted by a copy that quits for another: the running one shows its Settings, so the
    /// launch visibly did something.
    static let showSettings = Notification.Name("dev.onestage.showSettings")

    /// Calls `proceed` once no other copy runs. A copy still quitting gets `grace` seconds (the
    /// relaunch after granting permissions starts the new process while the old one restores
    /// its windows). If one is still running then, asks it to show Settings and quits.
    static func waitForOthers(grace: TimeInterval = 3, proceed: @escaping @MainActor () -> Void) {
        let deadline = Date().addingTimeInterval(grace)
        func check() {
            guard others().isEmpty else {
                if Date() < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { check() } }
                } else {
                    perfLog.notice("another OneStage is running; quitting")
                    DistributedNotificationCenter.default().postNotificationName(showSettings, object: nil, deliverImmediately: true)
                    NSApp.terminate(nil)
                }
                return
            }
            proceed()
        }
        check()
    }

    private static func others() -> [NSRunningApplication] {
        guard let id = Bundle.main.bundleIdentifier else { return [] }
        let own = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != own && !$0.isTerminated }
    }
}
