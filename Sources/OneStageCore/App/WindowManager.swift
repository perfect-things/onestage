import AppKit
import os

/// `log stream --predicate 'subsystem == "dev.onestage"'` shows switch timings.
let perfLog = Logger(subsystem: "dev.onestage", category: "perf")

/// Owns the layout: puts the active window in the content area and gets every other managed window
/// out of the way, then drives the sidebar.
///
/// Inactive windows are never left behind the active one (the user's call). macOS can only hide
/// whole apps, so an inactive window of *another* app has its app hidden (instant), and one of the
/// *same* app as the active window is minimized (Dock animation); OneStage's own windows are
/// ordered out (instant).
///
/// Switching must feel instant, so the switch path never waits: it shows and focuses the new
/// window, places it from the cached frame and updates the sidebar synchronously; the outgoing
/// window's thumbnail is taken and the window put away right after, off the critical path.
@MainActor
final class WindowManager {
    let store: SettingsStore
    let tracker = WindowTracker()
    let thumbnails = ThumbnailService()
    let sidebar = SidebarPanel()
    let animator = SwitchAnimator()
    /// The active window: the focused one, if a pair is active (see `activeIDs`).
    var activeID: UInt32? {
        didSet {
            if let id = activeID, let w = tracker.windows[id] { activePID = w.pid }
            // Full size is temporary: it ends when the focus leaves that window.
            if let zoomed = fullSizeID, zoomed != activeID { fullSizeID = nil }
        }
    }
    /// The window of the active group shown full size, over its partner, until toggled off or
    /// the focus leaves it (`toggleFullSize`).
    var fullSizeID: UInt32?
    /// Where the active window counts as being in the sidebar when it has no tile, for "Focus next /
    /// previous" (`SidebarWalk`).
    var walkCursor: Int?
    /// The command palette (`palette` command, its shortcut, the menu-bar item).
    lazy var palette = CommandPalette(manager: self)
    /// The app of the window that was active last; still known once that window is closed.
    var activePID: pid_t?
    /// The window groups, active or in the sidebar.
    var pairs = WindowPairs()
    /// Every window in the main area: one, or a pair.
    var activeIDs: [UInt32] { activeID.map { pairs.members(with: $0) } ?? [] }
    /// A window being dragged between the sidebar and the main area (WindowManager+Drag).
    var drag: Drag?
    /// Window changes were ignored during the drag; they are looked at when it ends.
    var changedDuringDrag = false
    /// Where active windows are while a drag previews a split, instead of where they belong.
    var preview: [UInt32: PreviewSlot] = [:]
    let dragOverlay = DragOverlay()
    let slider = WindowSlider()
    let dockBadges = DockBadges()
    var pictureRefresh: [UInt32: DispatchWorkItem] = [:]
    /// The width a window took when asked for a width (see `takesHalf`).
    var triedWidths: [UInt32: (asked: CGFloat, got: CGFloat)] = [:]
    /// "Keep maximised". Off, OneStage never moves or resizes a window, in a pair or not, except to
    /// where the user dropped it (`pendingOrigins`).
    var placesWindows: Bool { store.settings.keepMainWindowMaximised }
    /// With "Keep maximised" off: where windows are being sent until they are there: a dropped tile's
    /// window to the drop, one dragged into the sidebar back to its place before the drag.
    var pendingOrigins: [UInt32: CGPoint] = [:]
    /// Commands that are the app's own (Settings, Pause, Quit), by name; `AppController` sets them.
    var appCommands: [String: () -> Void] = [:]
    var layout = Layout(sidebar: nil, content: .zero)
    var running = false
    var pendingActiveSnapshot: DispatchWorkItem?
    /// The delayed show of an animated switch; cancelled by a newer switch.
    var pendingShow: DispatchWorkItem?
    /// The sidebar's order under "Like Stage Manager" (in memory: window IDs don't survive a
    /// relaunch of the apps anyway).
    var stripOrder: [UInt32] = []
    /// The user's own order, used while that ordering is chosen.
    var manualOrder = ManualOrder() {
        didSet {
            guard manualOrder != oldValue, let data = try? JSONEncoder().encode(manualOrder) else { return }
            UserDefaults.standard.set(data, forKey: Self.manualOrderKey)
        }
    }
    private static let manualOrderKey = "manualOrder.v1"
    /// Active windows have a tile too: switching then moves no tile in the Stage Manager order.
    var showsActive: Bool { store.settings.showActiveInSidebar }
    var isManual: Bool { store.settings.ordering == .manual }
    /// Polls for the mouse release while the user drags or resizes the active window.
    var releaseWatch: Timer?
    /// Runs while a setting is being changed with the mouse button down (see `settingsChanged`).
    var settingsRelease: Timer?
    /// The next check of each active window's frame after a correction.
    var pendingChecks: [UInt32: DispatchWorkItem] = [:]
    /// The window the last click switch left (debug hook "prev").
    var lastOutgoing: UInt32?
    /// Window IDs seen by the last `windowsChanged`, to spot new ones.
    var knownIDs = Set<UInt32>()
    nonisolated(unsafe) private var desktopClicks: Any?
    /// The window the last fold put away, restored by the next click on the desktop.
    var foldedID: UInt32?

    static func nearlyEqual(_ a: CGRect, _ b: CGRect) -> Bool { WindowRules.nearlyEqual(a, b) }
    /// Apps we hid and windows we put away, restored on pause/quit. Saved as they change
    /// (`PutAwayRecord`), so the next run can restore them after a crash.
    let putAwayLedger = PutAwayLedger()

    /// Takes over what a run that ended without restoring it (a crash) left hidden or put away,
    /// so Pause and Quit put it back too. Read before anything is hidden, so it holds only that run's.
    private func adoptPreviousRecord() {
        var running: [Int32: String] = [:]
        for app in NSWorkspace.shared.runningApplications { if let id = app.bundleIdentifier { running[app.processIdentifier] = id } }
        let valid = putAwayLedger.adoptPrevious(running: running, windows: Set(tracker.windows.keys))
        if !valid.isEmpty { perfLog.notice("previous run left \(valid.apps.count) apps hidden, \(valid.windows.count) windows put away") }
    }
    /// When we last showed the active window ourselves: until the apps confirm, a rescan may still
    /// read it as hidden, which must not be mistaken for the user hiding it.
    var shownAt = Date.distantPast
    /// The window the user just clicked and when. For a moment afterwards the previous app is
    /// still frontmost and its focus notifications must not switch back.
    var clicked: (id: UInt32, at: ContinuousClock.Instant)?
    /// Looks at the focus again once the grace is over (`recheckFocus`).
    var focusRecheck: Task<Void, Never>?
    /// The `clicked` time of the last switch whose app did come to the front (`finishSwitch`).
    var landedClick: ContinuousClock.Instant?

    init(store: SettingsStore) {
        self.store = store
        if let data = UserDefaults.standard.data(forKey: Self.manualOrderKey),
           let saved = try? JSONDecoder().decode(ManualOrder.self, from: data) { manualOrder = saved }
        tracker.onChange = { [weak self] in self?.windowsChanged() }
        tracker.onFocus = { [weak self] id in self?.focused(id) }
        tracker.onGeometryChange = { [weak self] id in self?.geometryChanged(id) }
        thumbnails.onUpdate = { [weak self] id in
            guard let self else { return }
            sidebar.setThumbnail(id, thumbnails.cache[id]?.layerContents)
        }
        dockBadges.onChange = { [weak self] in
            guard let self, running else { return }
            for w in tracker.windows.values { sidebar.setBadge(w.windowID, badge(of: w)) }
        }
        sidebar.onClick = { [weak self] id in self?.activate(id) }
        sidebar.onButton = { [weak self] action in
            switch action {
            case .close(let id): self?.close(id)
            case .split(let id): self?.split(id)
            }
        }
        sidebar.onDrag = { [weak self] id in self?.beginTileDrag(id) }
        sidebar.onEmptyClick = { [weak self] in self?.fold() }
        // A click on the desktop (wallpaper or icons) folds the active window, like Stage Manager.
        // Clicks in other apps only reach a global monitor; ours (the sidebar) come above.
        desktopClicks = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            let point = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                guard let self, self.running, DesktopHit.isDesktop(at: point) else { return }
                self.fold()
            }
        }
        sidebar.onHover = { [weak self] id in self?.hovered(id) }
        // A switch is likely: make sure the active window's picture is current, so the switch
        // can animate it at once (borrowed from eugene-tea/stage-manager's "switch likely").
        sidebar.onPointerEnter = { [weak self] in
            guard let self else { return }
            for id in activeIDs { Task { await thumbnails.refresh(id, ifOlderThan: 1) } }
        }
        // Development hook, off unless `defaults write dev.onestage.app debugHooks -bool true`:
        // a distributed notification "dev.onestage.debug.switch" with object "N" acts like a
        // click on the N-th sidebar tile (1-based), so switches can be driven and measured from
        // a shell.
        if UserDefaults.standard.bool(forKey: "debugHooks") {
            // Object "N" or "N|/dir": with a directory, screenshots of the whole display are
            // saved there at fixed moments of the switch (to judge the animation by its look).
            DistributedNotificationCenter.default().addObserver(forName: .init("dev.onestage.debug.switch"), object: nil, queue: .main) { [weak self] n in
                let parts = (n.object as? String)?.split(separator: "|", maxSplits: 1).map(String.init) ?? []
                let index = parts.first == "prev" ? 0 : parts.first.flatMap(Int.init)
                let shotDir = parts.count > 1 ? parts[1] : nil
                MainActor.assumeIsolated {
                    guard let self, let index else { return }
                    if let shotDir { DebugShots.schedule(into: shotDir, at: [0.4, 0.47, 0.53, 0.6, 0.68, 0.8]) }
                    // "prev": the window the last switch left (its tile is still filling).
                    if index == 0, let prev = self.lastOutgoing { self.activate(prev); return }
                    let ordered = self.sidebar.orderedIDs
                    guard ordered.indices.contains(index - 1) else { return }
                    self.activate(ordered[index - 1])
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
        // AX notifications sent while the Mac slept are lost, and apps can come back with windows
        // moved (displays reconnecting) or changed: read everything again after a wake.
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.woke() }
            }
        }
    }

    private var wakeCheck: DispatchWorkItem?

    /// After a wake (system or display): rescan every app, then, once things settle, put the active
    /// window back in place and take fresh pictures. Both wake notices come together; one pass runs.
    private func woke() {
        guard running else { return }
        tracker.scheduleRefresh(pid: nil)
        wakeCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self, running else { return }
            perfLog.notice("wake: relayout")
            relayout()
            for id in activeIDs { Task { await thumbnails.refresh(id) } }
        }
        wakeCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + Timings.afterWake, execute: check)
    }

    func start() {
        guard !running else { return }
        running = true
        tracker.start()
        adoptPreviousRecord()
        dockBadges.start { [store] in store.settings.showBadges && store.settings.sidebarPosition != .hidden }
        knownIDs = Set(tracker.windows.keys)
        activeID = tracker.focusedWindowID() ?? tracker.windows.values.first(where: \.isVisible)?.windowID
        // Nothing on screen (every window hidden or minimized, e.g. after a crash of ours):
        // bring one back rather than show an empty main area.
        if activeID == nil, let w = tracker.windows.values.first(where: { !$0.isMinimized }) ?? tracker.windows.values.first {
            w.bringBack()
            tracker.markShown(w.windowID)
            activeID = w.windowID
        }
        if let id = activeID { tracker.noteActivated(id) }
        placeActive()
        relayoutSidebar()
        // Seed thumbnails: on-screen windows first (best content), then put the inactive ones
        // away; hidden and minimized windows after (the window server captures those too).
        Task {
            let all = Array(tracker.windows.values)
            for w in all where w.isVisible { await thumbnails.refresh(w.windowID) }
            relayout()
            for w in all where !w.isVisible { await thumbnails.refresh(w.windowID) }
        }
    }

    /// Stops managing and puts back what we hid or put away.
    func stop() {
        guard running else { return }
        cancelDrag()
        running = false
        pendingOrigins = [:]
        dockBadges.stop()
        sidebar.setFrame(nil, vertical: true)
        let restore = putAwayLedger.takeAll()
        for pid in restore.apps.keys { NSRunningApplication(processIdentifier: pid)?.unhide() }
        for id in restore.windows { tracker.windows[id]?.bringBack() }
        for id in activeIDs where id != activeID { tracker.windows[id]?.show() }
        if let id = activeID { tracker.windows[id]?.bringBack() }
    }

    var isRunning: Bool { running }
}
