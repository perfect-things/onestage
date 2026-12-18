import AppKit
import ApplicationServices

/// A standard window of another app, on the current Space, that OneWindow manages.
public struct ManagedWindow: SortableWindow {
    public let windowID: UInt32
    public let pid: pid_t
    public let bundleID: String?
    public let appName: String
    public var title: String
    let element: AXUIElement
    /// False for fixed-size (tool) windows: they are centred instead of stretched.
    public var isResizable: Bool
    public var lastActivated: UInt64 = 0

    public var sortTitle: String { "\(appName) \(title)" }
    public var displayTitle: String { title.isEmpty ? appName : title }
}

/// Keeps the list of managed windows current, from AX notifications and NSWorkspace events.
///
/// Scope (v1): standard, non-minimized windows of regular apps on the current Space.
/// AX only reports windows on the current Space; other Spaces are a later addition
/// (see spikes/FINDINGS.md §4).
@MainActor
final class WindowTracker {
    private(set) var windows: [UInt32: ManagedWindow] = [:]
    /// Called after the window list changed (added, removed, retitled).
    var onChange: (() -> Void)?
    /// Called when the user (or an app) focused a managed window by any means: ⌘Tab, Dock, click.
    var onFocus: ((UInt32) -> Void)?

    private var observers: [pid_t: AXObserver] = [:]
    private var activationClock: UInt64 = 0
    private var refreshPending = false
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            }
        }
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.focusedWindowMayHaveChanged() }
        }
        refresh()
    }

    func noteActivated(_ id: UInt32) {
        activationClock += 1
        windows[id]?.lastActivated = activationClock
    }

    /// The focused window of the frontmost app, if it is a managed one.
    func focusedWindowID() -> UInt32? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ownPID,
              let el: AXUIElement = AX.value(AX.app(app.processIdentifier), kAXFocusedWindowAttribute) else { return nil }
        return id(for: el, pid: app.processIdentifier).flatMap { windows[$0] != nil ? $0 : nil }
    }

    // MARK: - Enumeration

    func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        // Coalesce bursts (an app opening several windows posts one notification each).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshPending = false
                self?.refresh()
            }
        }
    }

    func refresh() {
        var found: [UInt32: ManagedWindow] = [:]
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isHidden
        }
        for app in apps {
            let pid = app.processIdentifier
            observe(pid)
            let (err, elements) = AX.windows(of: pid)
            guard err == .success else { continue }   // -25211: this app isn't allowed; skip it
            for el in elements {
                guard (AX.value(el, kAXSubroleAttribute) as String?) == (kAXStandardWindowSubrole as String),
                      (AX.value(el, kAXMinimizedAttribute) as Bool?) != true,
                      let wid = id(for: el, pid: pid) else { continue }
                var w = windows[wid] ?? ManagedWindow(
                    windowID: wid, pid: pid, bundleID: app.bundleIdentifier,
                    appName: app.localizedName ?? app.bundleIdentifier ?? "App",
                    title: "", element: el, isResizable: true)
                w.title = AX.value(el, kAXTitleAttribute) ?? ""
                w.isResizable = AX.isSettable(el, kAXSizeAttribute)
                found[wid] = w
            }
        }
        // Forget observers of apps that quit.
        for pid in observers.keys where !apps.contains(where: { $0.processIdentifier == pid }) { observers[pid] = nil }
        let changed = Set(found.keys) != Set(windows.keys) || found.contains { windows[$0.key]?.title != $0.value.title }
        windows = found
        if changed { onChange?() }
    }

    /// CGWindowID for an AX window: the private lookup, else match by frame among the app's on-screen windows.
    private func id(for el: AXUIElement, pid: pid_t) -> UInt32? {
        if let wid = AXPrivate.windowID(of: el) { return wid }
        guard let frame = AX.frame(el),
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        for info in list where (info[kCGWindowOwnerPID as String] as? pid_t) == pid && (info[kCGWindowLayer as String] as? Int) == 0 {
            if let b = info[kCGWindowBounds as String] as? NSDictionary,
               let r = CGRect(dictionaryRepresentation: b), r.integral == frame.integral {
                return info[kCGWindowNumber as String] as? UInt32
            }
        }
        return nil
    }

    // MARK: - AX observers

    private static let notifications = [
        kAXWindowCreatedNotification, kAXUIElementDestroyedNotification, kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification, kAXTitleChangedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]

    private func observe(_ pid: pid_t) {
        guard observers[pid] == nil else { return }
        let callback: AXObserverCallback = { _, _, note, refcon in
            guard let refcon else { return }
            let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
            let name = note as String
            // The run-loop source is on the main run loop.
            MainActor.assumeIsolated { tracker.handle(name) }
        }
        var obs: AXObserver?
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let app = AX.app(pid), refcon = Unmanaged.passUnretained(self).toOpaque()
        for n in Self.notifications { AXObserverAddNotification(obs, app, n as CFString, refcon) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observers[pid] = obs
    }

    private func handle(_ name: String) {
        switch name {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            focusedWindowMayHaveChanged()
        default:
            scheduleRefresh()
        }
    }

    private func focusedWindowMayHaveChanged() {
        // A just-created window may not be in the list yet: refresh first if unknown.
        if let id = focusedWindowID() { onFocus?(id); return }
        refresh()
        if let id = focusedWindowID() { onFocus?(id) }
    }
}
