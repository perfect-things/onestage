import AppKit
import ApplicationServices

/// A window of another app (or one of OneWindow's own), on the current Space, shown in the sidebar.
public struct ManagedWindow: SortableWindow {
    public let windowID: UInt32
    public let pid: pid_t
    public let bundleID: String?
    public let appName: String
    public var title: String
    /// How the window is driven: AX for other apps, AppKit for OneWindow's own windows (AX calls
    /// into our own process from the main thread could deadlock; Wicher reads them from NSApp too).
    let handle: Handle
    /// False for fixed-size (tool) windows: they are centred instead of stretched.
    public var isResizable: Bool
    public var isMinimized: Bool = false
    /// Its app is hidden (⌘H), or, for our own windows, ordered out by us.
    public var isAppHidden: Bool = false
    public var lastActivated: UInt64 = 0
    /// Frame (AX coordinates) as of the last scan or placement. Switching uses this instead of
    /// asking the app, which may be busy un-hiding and take up to the AX timeout to answer.
    public var knownFrame: CGRect?

    /// Minimized and hidden windows are listed in the sidebar but not placed in the content area.
    public var isVisible: Bool { !isMinimized && !isAppHidden }

    public var sortTitle: String { "\(appName) \(title)" }
    public var displayTitle: String { title.isEmpty ? appName : title }
}

/// OneWindow's own windows that it put away with `orderOut` (instant, unlike minimizing, which
/// animates to the Dock). They stay in the sidebar until the user closes them.
@MainActor enum OwnWindows {
    static var putAway = Set<Int>()
}

extension ManagedWindow {
    enum Handle {
        case ax(AXUIElement)
        /// One of OneWindow's own windows, by `NSWindow.windowNumber`.
        case own(Int)
    }

    var isOwn: Bool { if case .own = handle { true } else { false } }

    @MainActor private var ownWindow: NSWindow? {
        guard case .own(let n) = handle else { return nil }
        return NSApp.windows.first { $0.windowNumber == n }
    }

    /// Live frame in AX coordinates (top-left origin). Costs an AX round trip for other apps.
    @MainActor var liveFrame: CGRect? {
        switch handle {
        case .ax(let el): AX.frame(el)
        case .own: ownWindow.map { ScreenGeometry.toAX($0.frame) }
        }
    }

    @MainActor func setFrame(_ r: CGRect) {
        switch handle {
        case .ax(let el): AX.setFrame(el, r, resize: isResizable)
        case .own:
            guard let win = ownWindow else { return }
            var f = ScreenGeometry.toAppKit(r)
            if !isResizable { f.size = win.frame.size }
            win.setFrame(f, display: true)
        }
    }

    /// Gets an inactive window out of the way without hiding its app: other apps' windows are
    /// minimized (the only per-window option macOS offers); our own are ordered out, instantly.
    @MainActor func putAway() {
        switch handle {
        case .ax(let el): AX.setBool(el, kAXMinimizedAttribute, true)
        case .own(let n):
            OwnWindows.putAway.insert(n)
            ownWindow?.orderOut(nil)
        }
    }

    /// Moves the window without resizing it (one AX call, about 1 ms).
    @MainActor func setOrigin(_ p: CGPoint) {
        switch handle {
        case .ax(let el): AX.setPosition(el, p)
        case .own:
            guard let win = ownWindow else { return }
            win.setFrameOrigin(ScreenGeometry.toAppKit(CGRect(origin: p, size: win.frame.size)).origin)
        }
    }

    /// The width the window takes when asked for `width`: at least its minimum, which apps don't
    /// publish. The window is left at that size. Works on hidden and minimized windows too.
    @MainActor func tryWidth(_ width: CGFloat) -> CGFloat {
        guard let size = liveFrame?.size else { return width }
        guard isResizable else { return size.width }
        switch handle {
        case .ax(let el):
            AXUIElementSetMessagingTimeout(el, 0.5)   // a hung app mustn't hold up the drag
            defer { AXUIElementSetMessagingTimeout(el, 0) }
            AX.unanimated(el) { AX.setSize(el, CGSize(width: width, height: size.height)) }
            return AX.size(el)?.width ?? width
        case .own:
            guard let win = ownWindow else { return width }
            return max(width, win.minSize.width, win.frameRect(forContentRect: CGRect(origin: .zero, size: win.contentMinSize)).width)
        }
    }

    /// Shows the window (unhide / un-minimize) on top of its app's windows, without focusing it:
    /// the other window of a pair.
    @MainActor func show() {
        switch handle {
        case .ax(let el):
            NSRunningApplication(processIdentifier: pid)?.unhide()
            AX.setBool(el, kAXMinimizedAttribute, false)
            AXUIElementPerformAction(el, kAXRaiseAction as CFString)
        case .own(let n):
            guard let win = ownWindow else { return }
            OwnWindows.putAway.remove(n)
            if win.isMiniaturized { win.deminiaturize(nil) }
            win.orderFrontRegardless()
        }
    }

    /// Closes the window as its close button does.
    @MainActor func close() async -> AX.CloseResult {
        switch handle {
        case .ax(let el): return await AX.close(el, pid: pid)
        case .own(let n):
            OwnWindows.putAway.remove(n)
            ownWindow?.close()
            return .closed
        }
    }

    /// Makes the window its app's focused one again, when the app is already active.
    @MainActor func refocus() {
        switch handle {
        case .ax(let el):
            AX.setBool(el, kAXMainAttribute, true)
            AX.setBool(el, kAXFocusedAttribute, true)
        case .own: ownWindow?.makeKeyAndOrderFront(nil)
        }
    }

    /// Shows the window (unhide / un-minimize) and gives it keyboard focus.
    ///
    /// Focus: since macOS 14 activation is cooperative. Only the *active* app may hand activation
    /// to another; a request from a background app (and AX `kAXFrontmostAttribute`) was measured
    /// as never taking effect. A click on the sidebar doesn't activate OneWindow, so OneWindow
    /// first activates itself (instant, like Wicher) and then activates the target app.
    @MainActor func bringBack() {
        switch handle {
        case .ax(let el):
            let app = NSRunningApplication(processIdentifier: pid)
            // Unconditional: the cached hidden/minimized flags can lag behind reality, and both
            // calls are no-ops when there is nothing to undo.
            app?.unhide()
            AX.setBool(el, kAXMinimizedAttribute, false)
            SelfActivation.activate()
            app?.activate(from: NSRunningApplication.current, options: [])
            AX.setBool(AX.app(pid), kAXFrontmostAttribute, true)
            AX.setBool(el, kAXMainAttribute, true)
            AX.setBool(el, kAXFocusedAttribute, true)
            AXUIElementPerformAction(el, kAXRaiseAction as CFString)
        case .own(let n):
            guard let win = ownWindow else { return }
            OwnWindows.putAway.remove(n)
            if win.isMiniaturized { win.deminiaturize(nil) }
            SelfActivation.activate()
            win.makeKeyAndOrderFront(nil)
        }
    }
}

/// Makes OneWindow the active app at once. Only the deprecated `activate(ignoringOtherApps:)`
/// does this from the background; `NSApp.activate()` is cooperative and was measured as a
/// 0.5–1 s delay before the Settings window appeared. Same approach as Wicher.
@MainActor enum SelfActivation {
    static func activate() { (NSApp as SelfActivating).activateIgnoringOtherApps() }
}

@MainActor private protocol SelfActivating { func activateIgnoringOtherApps() }

extension NSApplication: SelfActivating {
    @available(macOS, deprecated: 14)
    fileprivate func activateIgnoringOtherApps() { activate(ignoringOtherApps: true) }
}

/// Keeps the list of managed windows current, from AX notifications and NSWorkspace events.
///
/// Scope (v1): the windows `WindowFilter` accepts (standard windows of any non-prohibited app,
/// minimized and hidden ones included) on the current Space. AX only reports windows on the
/// current Space; other Spaces are a later addition (see spikes/FINDINGS.md §4).
///
/// Speed: a full scan is ~0.5 s cold (helper processes time out on AX), so after `start` only the
/// apps that posted a notification are rescanned, debounced, and agent apps without a plausible
/// window in the window server's list are never asked at all.
@MainActor
final class WindowTracker {
    private(set) var windows: [UInt32: ManagedWindow] = [:]
    /// When set (diagnostics only), refresh records why each AX window was skipped.
    var rejections: [String]?
    /// Called after the window list changed (added, removed, retitled, minimized, hidden).
    var onChange: (() -> Void)?
    /// Called when a managed window was moved or resized (by the user, the app, zoom, tiling).
    var onGeometryChange: ((UInt32) -> Void)?
    /// Called when the user (or an app) focused a managed window by any means: ⌘Tab, Dock, click.
    var onFocus: ((UInt32) -> Void)?

    private var observers: [pid_t: AXObserver] = [:]
    private var activationClock: UInt64 = 0
    /// Windows we closed. The window server may keep them (apps reuse windows), see `scan`.
    private var closed = Set<UInt32>()
    private var pendingPIDs = Set<pid_t>()
    private var pendingFull = false
    private var refreshScheduled = false
    /// Observer registrations retried per app while it finishes launching.
    private var observeRetries: [pid_t: Int] = [:]
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated { self?.scheduleRefresh(pid: pid) }
            }
        }
        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh(pid: nil) }
        }
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.focusedWindowMayHaveChanged() }
        }
        // Our own windows: AX observers don't cover our process, AppKit notifications do.
        let own = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            own.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                nonisolated(unsafe) let object = n.object   // delivered on the main queue
                let closing = n.name == NSWindow.willCloseNotification
                MainActor.assumeIsolated {
                    guard let win = object as? NSWindow, !(win is NSPanel) else { return }
                    // Closed by the user: no longer "put away", it's gone.
                    if closing { OwnWindows.putAway.remove(win.windowNumber) }
                    self?.scheduleRefresh(pid: self?.ownPID)
                }
            }
        }
        // Our own windows' moves and resizes (AX doesn't report our process).
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            own.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                nonisolated(unsafe) let object = n.object
                MainActor.assumeIsolated {
                    guard let win = object as? NSWindow, !(win is NSPanel), let self else { return }
                    guard let wid = UInt32(exactly: win.windowNumber) else { return }  // -1 before it is on screen
                    if self.windows[wid] != nil { self.onGeometryChange?(wid) }
                }
            }
        }
        own.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] n in
            nonisolated(unsafe) let object = n.object
            MainActor.assumeIsolated {
                guard let win = object as? NSWindow, !(win is NSPanel), let self else { return }
                guard let wid = UInt32(exactly: win.windowNumber) else { return }  // -1 before it is on screen
                if self.windows[wid] == nil { self.refresh(pids: [self.ownPID]) }
                if self.windows[wid] != nil { self.onFocus?(wid) }
            }
        }
        refresh(pids: nil)
    }

    func noteActivated(_ id: UInt32) {
        activationClock += 1
        windows[id]?.lastActivated = activationClock
    }

    // MARK: - Optimistic updates (what we just did, before the apps confirm it)

    func markShown(_ id: UInt32) {
        guard let pid = windows[id]?.pid else { return }
        windows[id]?.isMinimized = false
        for k in windows.keys where windows[k]?.pid == pid && !(windows[k]?.isOwn ?? false) { windows[k]?.isAppHidden = false }
        windows[id]?.isAppHidden = false
    }

    /// Whether the app has any window left, of any kind, on any Space. True when in doubt.
    func hasWindows(_ pid: pid_t) -> Bool {
        let (error, elements) = AX.windows(of: pid)
        guard error == .success || error == .noValue else { return true }
        if elements.contains(where: { AX.size($0).map(WindowFilter.isPlausible) ?? false }) { return true }
        let current = SpacesPrivate.current()
        return Self.windowFacts().contains { id, fact in
            fact.pid == pid && WindowFilter.isPlausible(fact.size)
                && WindowFilter.isOpenElsewhere(layer: fact.layer, size: fact.size, spaces: SpacesPrivate.spaces(of: id), current: current)
        }
    }

    func markClosed(_ id: UInt32) {
        closed.insert(id)
        windows[id] = nil
    }

    func markAppHidden(_ pid: pid_t) {
        for k in windows.keys where windows[k]?.pid == pid { windows[k]?.isAppHidden = true }
    }

    func markPutAway(_ id: UInt32) {
        if windows[id]?.isOwn == true { windows[id]?.isAppHidden = true } else { windows[id]?.isMinimized = true }
    }

    func setKnownFrame(_ id: UInt32, _ frame: CGRect) { windows[id]?.knownFrame = frame }

    /// The focused window of the frontmost app, if it is a managed one.
    func focusedWindowID() -> UInt32? {
        if NSApp.isActive, let key = NSApp.keyWindow, !(key is NSPanel) {
            let wid = UInt32(key.windowNumber)
            return windows[wid] != nil ? wid : nil
        }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ownPID,
              let el: AXUIElement = AX.value(AX.app(app.processIdentifier), kAXFocusedWindowAttribute) else { return nil }
        return id(for: el, pid: app.processIdentifier).flatMap { windows[$0] != nil ? $0 : nil }
    }

    /// The frontmost normal (layer 0) window on screen, ours included.
    static func topmostWindowID() -> UInt32? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return list.first { ($0[kCGWindowLayer as String] as? Int) == 0 }?[kCGWindowNumber as String] as? UInt32
    }

    // MARK: - Enumeration

    /// Rescans `pid` (nil: everything) after a short pause, so a burst of notifications and an app
    /// that is busy un-hiding cost one scan, not many.
    func scheduleRefresh(pid: pid_t?) {
        if let pid { pendingPIDs.insert(pid) } else { pendingFull = true }
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshScheduled = false
                let pids = self.pendingFull ? nil : self.pendingPIDs
                self.pendingPIDs = []; self.pendingFull = false
                self.refresh(pids: pids)
            }
        }
    }

    /// Rescans the given apps (nil: all) and replaces their entries.
    func refresh(pids: Set<pid_t>?) {
        let started = ContinuousClock.now
        defer { perfLog.notice("rescan \(pids.map { "\($0.count) app(s)" } ?? "all", privacy: .public): \((ContinuousClock.now - started).ms) ms") }
        let facts = Self.windowFacts()
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy != .prohibited && !$0.isTerminated
        }
        let runningPIDs = Set(running.map(\.processIdentifier))
        var found = windows.filter { k, w in
            runningPIDs.contains(w.pid) && (pids.map { !$0.contains(w.pid) } ?? false)
        }
        // Agent apps own lots of helper processes (Raycast, Universal Control…) that time out on AX.
        // Only ask those that have a plausibly sized normal window somewhere.
        let agentsWithWindows = Set(facts.values.filter {
            $0.layer == 0 && $0.size.width >= WindowFilter.minAgentSize.width && $0.size.height >= WindowFilter.minAgentSize.height
        }.map(\.pid))

        for app in running {
            let pid = app.processIdentifier
            guard pid != ownPID, pids?.contains(pid) ?? true else { continue }
            let regular = app.activationPolicy == .regular
            if !regular && !agentsWithWindows.contains(pid) { continue }
            for (wid, w) in scan(app, regular: regular, facts: facts) { found[wid] = w }
        }
        if pids?.contains(ownPID) ?? true {
            for (wid, w) in ownWindows() { found[wid] = w }
        }
        // Forget observers of apps that quit.
        for pid in observers.keys where !runningPIDs.contains(pid) { observers[pid] = nil }
        let changed = Set(found.keys) != Set(windows.keys) || found.contains { k, v in
            let old = windows[k]
            return old?.title != v.title || old?.isMinimized != v.isMinimized || old?.isAppHidden != v.isAppHidden
        }
        windows = found
        if changed { onChange?() }
    }

    private func scan(_ app: NSRunningApplication, regular: Bool, facts: [UInt32: WindowFact]) -> [UInt32: ManagedWindow] {
        let pid = app.processIdentifier
        let (err, elements) = AX.windows(of: pid)
        if err != .success && err != .noValue { rejections?.append("\(app.localizedName ?? "?"): AX error \(err.rawValue)") }
        if err == .apiDisabled { return [:] }   // this app isn't allowed (user chose "Choose Apps")
        if regular || !elements.isEmpty { observe(pid) }
        // AX's answer is current; NSRunningApplication.isHidden is updated asynchronously.
        let hidden = (AX.value(AX.app(pid), kAXHiddenAttribute) as Bool?) ?? app.isHidden
        var result: [UInt32: ManagedWindow] = [:]
        for el in elements {
            let wid = id(for: el, pid: pid)
            let fact = wid.flatMap { facts[$0] }
            let minimized = (AX.value(el, kAXMinimizedAttribute) as Bool?) ?? false
            let frame = AX.frame(el)
            let candidate = WindowFilter.Candidate(
                subrole: AX.value(el, kAXSubroleAttribute), minimized: minimized,
                appIsRegular: regular, appHidden: hidden,
                onScreen: fact?.onScreen ?? false, size: frame?.size ?? fact?.size, layer: fact?.layer)
            guard let wid, WindowFilter.accepts(candidate) else {
                rejections?.append("\(app.localizedName ?? "?") '\(AX.value(el, kAXTitleAttribute) ?? "")': wid=\(wid.map(String.init) ?? "nil") \(candidate)")
                continue
            }
            var w = windows[wid] ?? ManagedWindow(
                windowID: wid, pid: pid, bundleID: app.bundleIdentifier,
                appName: app.localizedName ?? app.bundleIdentifier ?? "App",
                title: "", handle: .ax(el), isResizable: true)
            let title: String = AX.value(el, kAXTitleAttribute) ?? ""
            if !title.isEmpty || w.title.isEmpty { w.title = title }
            w.isResizable = AX.isSettable(el, kAXSizeAttribute)
            w.isMinimized = minimized
            w.isAppHidden = hidden
            if let frame { w.knownFrame = frame }
            result[wid] = w
            closed.remove(wid)
        }
        // A hidden app may answer AX with no windows. Keep what we knew while the window server
        // still has those windows (same idea as Wicher's CGWindowList fallback).
        if result.isEmpty && hidden {
            for (wid, var w) in windows where w.pid == pid && facts[wid] != nil && !closed.contains(wid) {
                w.isAppHidden = true
                result[wid] = w
            }
        }
        return result
    }

    /// OneWindow's own titled windows (Settings), from NSApp: panels (the sidebar) excluded.
    private func ownWindows() -> [UInt32: ManagedWindow] {
        var result: [UInt32: ManagedWindow] = [:]
        for win in NSApp.windows where !(win is NSPanel) && win.styleMask.contains(.titled) && win.windowNumber > 0
            && (win.isVisible || win.isMiniaturized || OwnWindows.putAway.contains(win.windowNumber)) {
            let wid = UInt32(win.windowNumber)   // > 0, checked above
            var w = windows[wid] ?? ManagedWindow(windowID: wid, pid: ownPID, bundleID: Bundle.main.bundleIdentifier,
                                                  appName: "OneWindow", title: "", handle: .own(win.windowNumber),
                                                  isResizable: true)
            w.title = win.title
            w.isResizable = win.styleMask.contains(.resizable)
            w.isMinimized = win.isMiniaturized
            // Ordered out by us: listed, but not on screen (treated like a hidden app's window).
            w.isAppHidden = OwnWindows.putAway.contains(win.windowNumber)
            w.knownFrame = ScreenGeometry.toAX(win.frame)
            result[wid] = w
        }
        return result
    }

    struct WindowFact { let pid: pid_t; let layer: Int; let size: CGSize; let onScreen: Bool }

    /// Owner, layer, size and on-screen state of every window the window server knows (all
    /// Spaces). Numbers only, never titles, so this needs no Screen Recording permission.
    private static func windowFacts() -> [UInt32: WindowFact] {
        let onScreen = Set(((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [])
            .compactMap { $0[kCGWindowNumber as String] as? UInt32 })
        var facts: [UInt32: WindowFact] = [:]
        for info in (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? [] {
            guard let id = info[kCGWindowNumber as String] as? UInt32 else { continue }
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
            facts[id] = WindowFact(pid: info[kCGWindowOwnerPID as String] as? pid_t ?? 0,
                                   layer: info[kCGWindowLayer as String] as? Int ?? 0,
                                   size: bounds?.size ?? .zero, onScreen: onScreen.contains(id))
        }
        return facts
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
        kAXWindowMovedNotification, kAXWindowResizedNotification,
    ]

    private func observe(_ pid: pid_t) {
        guard observers[pid] == nil else { return }
        let callback: AXObserverCallback = { _, element, note, refcon in
            guard let refcon else { return }
            let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
            let name = note as String
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            let wid = AXPrivate.windowID(of: element)
            // The run-loop source is on the main run loop.
            MainActor.assumeIsolated { tracker.handle(name, pid: pid, window: wid) }
        }
        var obs: AXObserver?
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let app = AX.app(pid), refcon = Unmanaged.passUnretained(self).toOpaque()
        let errors = Self.notifications.map { AXObserverAddNotification(obs, app, $0 as CFString, refcon) }
        // An app that is still launching refuses every registration (cannotComplete). Keeping
        // that observer would leave the app unwatched for good (its first window never seen), so
        // drop it and try again shortly.
        if errors.contains(.cannotComplete) {
            let tries = observeRetries[pid, default: 0] + 1
            observeRetries[pid] = tries
            if tries <= 40 {   // ~12 s
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.scheduleRefresh(pid: pid) }
            }
            return
        }
        // Watched only now: windows it created meanwhile sent no notice, so look again.
        if observeRetries.removeValue(forKey: pid) != nil {
            for delay in [0.5, 1.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.scheduleRefresh(pid: pid) }
            }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observers[pid] = obs
    }

    private func handle(_ name: String, pid: pid_t, window: CGWindowID?) {
        switch name {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            focusedWindowMayHaveChanged(notifiedBy: pid)
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            // Geometry only: no rescan. The manager keeps the active window in the main area.
            if let window, windows[window] != nil { onGeometryChange?(window) }
        default:
            scheduleRefresh(pid: pid > 0 ? pid : nil)
        }
    }

    private func focusedWindowMayHaveChanged(notifiedBy pid: pid_t? = nil) {
        // A menu-bar app's window (Wicher's Settings) can come to the front without its app
        // becoming frontmost: the menu bar keeps showing the previous app. It counts when the app's
        // focused window is a managed one and is the topmost normal window on screen.
        if let pid, pid > 0, pid != ownPID, pid != NSWorkspace.shared.frontmostApplication?.processIdentifier {
            guard let el: AXUIElement = AX.value(AX.app(pid), kAXFocusedWindowAttribute),
                  let id = id(for: el, pid: pid), Self.topmostWindowID() == id else { return }
            if windows[id] == nil { refresh(pids: [pid]) }   // just opened
            if windows[id] != nil { onFocus?(id) }
            return
        }
        // A just-created window may not be in the list yet: rescan the front app if unknown.
        if let id = focusedWindowID() { onFocus?(id); return }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier { refresh(pids: [pid]) }
        if let id = focusedWindowID() { onFocus?(id) }
    }

    // MARK: - Diagnostics

    static func dump(to path: String) {
        let t = WindowTracker()
        t.rejections = []
        let t0 = Date()
        t.refresh(pids: nil)
        let first = Date().timeIntervalSince(t0)
        let t1 = Date()
        t.refresh(pids: nil)
        t.rejections?.insert(String(format: "full scan took %.0f ms (first), %.0f ms (second)", first * 1000, Date().timeIntervalSince(t1) * 1000), at: 0)
        let lines = t.windows.values.sorted { ($0.appName, $0.title) < ($1.appName, $1.title) }.map { w in
            "\(w.windowID)\t\(w.appName)\t\(w.title)\tresizable=\(w.isResizable) minimized=\(w.isMinimized) hidden=\(w.isAppHidden)"
        }
        let header = "control(all)=\(Permissions.canControlAllApps) screen=\(Permissions.canCaptureScreen) windows=\(lines.count)"
        try? ([header] + lines + ["", "skipped:"] + (t.rejections ?? [])).joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
