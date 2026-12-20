import AppKit

/// App icons by pid, cached: `NSRunningApplication.icon` goes to LaunchServices every time.
@MainActor enum AppIcons {
    private static var cache: [pid_t: NSImage] = [:]
    static func icon(for pid: pid_t) -> NSImage? {
        if let i = cache[pid] { return i }
        let i = NSRunningApplication(processIdentifier: pid)?.icon
        cache[pid] = i
        return i
    }
}
