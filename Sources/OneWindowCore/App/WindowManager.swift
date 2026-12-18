import AppKit
import os

/// `log stream --predicate 'subsystem == "dev.onewindow"'` shows switch timings.
let perfLog = Logger(subsystem: "dev.onewindow", category: "perf")

/// Owns the layout: puts the active window in the content area and gets every other managed window
/// out of the way, then drives the sidebar.
///
/// Inactive windows are never left behind the active one (the user's call). macOS can only hide
/// whole apps, so an inactive window of *another* app has its app hidden (instant), and one of the
/// *same* app as the active window is minimized (Dock animation); OneWindow's own windows are
/// ordered out (instant).
///
/// Switching must feel instant, so the switch path never waits: it shows and focuses the new
/// window, places it from the cached frame and updates the sidebar synchronously; the outgoing
/// window's thumbnail is taken and the window put away right after, off the critical path.
@MainActor
final class WindowManager {
    private let store: SettingsStore
    private let tracker = WindowTracker()
    private let thumbnails = ThumbnailService()
    private let sidebar = SidebarPanel()
    private var activeID: UInt32?
    private var layout = Layout(sidebar: nil, content: .zero)
    private var running = false
    private var pendingActiveSnapshot: DispatchWorkItem?
    /// Apps we hid and windows we put away, restored on pause/quit.
    private var hiddenByUs = Set<pid_t>()
    private var putAwayByUs = Set<UInt32>()
    /// When we last showed the active window ourselves: until the apps confirm, a rescan may still
    /// read it as hidden, which must not be mistaken for the user hiding it.
    private var shownAt = Date.distantPast
    /// The window the user just clicked and when. For a moment afterwards the previous app is
    /// still frontmost and its focus notifications must not switch back.
    private var clicked: (id: UInt32, at: ContinuousClock.Instant)?

    init(store: SettingsStore) {
        self.store = store
        tracker.onChange = { [weak self] in self?.windowsChanged() }
        tracker.onFocus = { [weak self] id in self?.focused(id) }
        thumbnails.onUpdate = { [weak self] id in
            guard let self else { return }
            sidebar.setThumbnail(id, thumbnails.cache[id]?.layerContents)
        }
        sidebar.onClick = { [weak self] id in self?.activate(id) }
        sidebar.onHover = { [weak self] id in self?.hovered(id) }
        sidebar.onVisibleTilesChange = { [weak self] in self?.updateLiveCapture() }
        store.onChange = { [weak self] _ in self?.relayout() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
    }

    func start() {
        guard !running else { return }
        running = true
        tracker.start()
        activeID = tracker.focusedWindowID() ?? tracker.windows.values.first(where: \.isVisible)?.windowID
        if let id = activeID { tracker.noteActivated(id) }
        placeActive()
        relayoutSidebar()
        // Seed thumbnails while windows are still on screen, then put the inactive ones away.
        Task {
            for w in tracker.windows.values where w.isVisible { await thumbnails.snapshot(w.windowID) }
            relayout()
        }
    }

    /// Stops managing and puts back what we hid or put away.
    func stop() {
        guard running else { return }
        running = false
        sidebar.setFrame(nil, vertical: true)
        Task { await thumbnails.setLive([], fps: nil) }
        for pid in hiddenByUs { NSRunningApplication(processIdentifier: pid)?.unhide() }
        for id in putAwayByUs { tracker.windows[id]?.bringBack() }
        hiddenByUs = []; putAwayByUs = []
        if let id = activeID { tracker.windows[id]?.bringBack() }
    }

    var isRunning: Bool { running }

    // MARK: - Switching

    /// Sidebar click. Also re-focuses the active window: a click on the sidebar must never leave
    /// the keyboard focus there.
    private func activate(_ id: UInt32) {
        guard running, let w = tracker.windows[id] else { return }
        let t0 = ContinuousClock.now
        w.bringBack()
        let t1 = ContinuousClock.now
        clicked = (id, t1)
        if id == activeID && w.isVisible { return }
        switchTo(id)
        perfLog.info("click switch: bringBack \((t1 - t0).ms) ms, total \((ContinuousClock.now - t0).ms) ms (\(w.appName, privacy: .public))")
        // TODO: slide animation (outgoing thumbnail → its tile, incoming tile → content area),
        // duration = store.settings.animationSpeed.duration.
    }

    /// Focus changed by any means (⌘Tab, Dock, an app raising itself, our own activate).
    private func focused(_ id: UInt32) {
        guard running, id != activeID else { return }
        if let c = clicked, c.id != id, ContinuousClock.now - c.at < .milliseconds(700) {
            perfLog.debug("ignored stale focus report right after a click")
            return
        }
        let t0 = ContinuousClock.now
        switchTo(id)
        perfLog.info("focus switch: \((ContinuousClock.now - t0).ms) ms")
    }

    private func switchTo(_ id: UInt32) {
        let outgoing = activeID
        activeID = id
        shownAt = Date()
        tracker.markShown(id)
        if let pid = tracker.windows[id]?.pid { hiddenByUs.remove(pid) }
        putAwayByUs.remove(id)
        tracker.noteActivated(id)
        placeActive()
        relayoutSidebar()

        // Off the critical path: thumbnail of the window we left (it's covered by now, which still
        // yields its last frame; Safari video comes back black and is ignored), then put it away.
        let started = ContinuousClock.now
        let targetPID = tracker.windows[id]?.pid
        Task {
            // Measure what the user sees: when the window is really on screen.
            for _ in 0..<100 {
                if Self.isOnScreen(id) { perfLog.info("on screen after \((ContinuousClock.now - started).ms) ms"); break }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        if let outgoing, outgoing != id {
            Task {
                await thumbnails.snapshot(outgoing)
                // Hiding the frontmost app hands focus to the next app in line (often Finder), so
                // wait until the clicked window's app has really become frontmost.
                if let targetPID { await waitUntilFrontmost(targetPID) }
                guard running, activeID != outgoing, let w = tracker.windows[outgoing] else { return }
                putAway(w)   // regardless of cached flags: hiding a hidden app is a no-op
                // If focus still slipped away, put it back on the active window.
                if let a = activeID, let aw = tracker.windows[a], NSWorkspace.shared.frontmostApplication?.processIdentifier != aw.pid {
                    aw.bringBack()
                    perfLog.info("re-asserted focus after put away")
                }
                perfLog.info("outgoing snapshot + put away done after \((ContinuousClock.now - started).ms) ms")
            }
        }
        // Refresh the new window's thumbnail once it has settled.
        pendingActiveSnapshot?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in await self?.thumbnails.snapshot(id) }
        }
        pendingActiveSnapshot = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func waitUntilFrontmost(_ pid: pid_t) async {
        for _ in 0..<60 {   // up to ~0.6 s
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        perfLog.info("app \(pid) never became frontmost")
    }

    private static func isOnScreen(_ id: UInt32) -> Bool {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]])?.first
        else { return false }
        return (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
    }

    /// Hides the window's app, or puts the window away on its own when it shares the active
    /// window's app or is one of ours.
    private func putAway(_ w: ManagedWindow) {
        guard w.windowID != activeID else { return }
        let activePID = activeID.flatMap { tracker.windows[$0]?.pid }
        if w.pid == activePID || w.isOwn {
            w.putAway()
            tracker.markPutAway(w.windowID)
            putAwayByUs.insert(w.windowID)
        } else {
            NSRunningApplication(processIdentifier: w.pid)?.hide()
            tracker.markAppHidden(w.pid)
            hiddenByUs.insert(w.pid)
        }
    }

    private func hovered(_ id: UInt32) {
        guard store.settings.thumbnailMode == .hoverRefresh, tracker.windows[id]?.isVisible == true else { return }
        Task { await thumbnails.snapshot(id) }   // black frames are ignored, the old still stays
    }

    private func windowsChanged() {
        // The user closed, minimized or hid the active window: follow focus if it landed on a
        // managed window, else bring back the most recently used one (Stage Manager does the same).
        if let id = activeID, tracker.windows[id]?.isVisible != true, Date().timeIntervalSince(shownAt) > 1.5 {
            activeID = nil
            if let focused = tracker.focusedWindowID(), focused != id {
                switchTo(focused)
                return
            }
            if let next = tracker.windows.values.filter({ $0.windowID != id }).max(by: { $0.lastActivated < $1.lastActivated }) {
                activate(next.windowID)
                return
            }
        }
        relayout()
    }

    // MARK: - Layout

    /// Full pass: place the active window, put every other visible window away, redraw the sidebar.
    func relayout() {
        guard running else { return }
        placeActive()
        for w in tracker.windows.values where w.windowID != activeID && w.isVisible { putAway(w) }
        relayoutSidebar()
    }

    /// Places the active window from its cached frame; no AX read on the hot path.
    private func placeActive() {
        let s = store.settings
        layout = LayoutEngine.layout(screen: ScreenGeometry.usableArea, settings: s)
        guard let id = activeID, let w = tracker.windows[id] else { return }
        let size = w.knownFrame?.size ?? layout.content.size
        let target = LayoutEngine.windowFrame(content: layout.content, padding: s.windowPadding, windowSize: size, resizable: w.isResizable)
        if w.knownFrame?.integral != target {
            w.setFrame(target)
            tracker.setKnownFrame(id, target)
        }
    }

    private func relayoutSidebar() {
        let s = store.settings
        sidebar.setFrame(layout.sidebar, vertical: s.sidebarPosition.isVertical)
        let ordered = WindowSorting.sorted(Array(tracker.windows.values), by: s.ordering, manualOrder: s.manualOrder)
        let models = ordered.map { w in
            TileModel(windowID: w.windowID, title: w.displayTitle,
                      icon: s.showAppIcons ? AppIcons.icon(for: w.pid) : nil,
                      isActive: w.windowID == activeID, note: nil)
        }
        let aspect = layout.content.height > 0 ? layout.content.width / layout.content.height : 1.6
        sidebar.update(models, spacing: s.tileSpacing, aspect: aspect) { [thumbnails] id in thumbnails.cache[id]?.layerContents }
        // TODO: notification badges (reuse Wicher's DockBadges) when s.showBadges.
    }

    private func updateLiveCapture() {
        let fps = store.settings.thumbnailMode.liveFPS
        var visible = sidebar.visibleWindowIDs.filter { tracker.windows[$0]?.isVisible == true }
        if let a = activeID { visible.remove(a) }   // the active window is on screen anyway
        Task { await thumbnails.setLive(visible, fps: fps) }
    }
}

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

extension Duration {
    var ms: Int { Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000) }
}
