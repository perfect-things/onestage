import AppKit

/// App icons by pid, cached: `NSRunningApplication.icon` goes to LaunchServices every time. An entry
/// goes when its app quits, since its pid can be reused by another app.
@MainActor enum AppIcons {
    private static var cache: [pid_t: NSImage] = [:]
    private static var observer: NSObjectProtocol?

    static func icon(for pid: pid_t) -> NSImage? {
        if let i = cache[pid] { return i }
        if observer == nil {
            observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { n in
                let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated { if let pid { cache[pid] = nil } }
            }
        }
        let i = NSRunningApplication(processIdentifier: pid)?.icon
        cache[pid] = i
        return i
    }
}
