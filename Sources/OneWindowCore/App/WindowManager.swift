import AppKit
import os
import ScreenCaptureKit
import ImageIO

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
    private let animator = SwitchAnimator()
    private var activeID: UInt32?
    private var layout = Layout(sidebar: nil, content: .zero)
    private var running = false
    private var pendingActiveSnapshot: DispatchWorkItem?
    /// The delayed show of an animated switch; cancelled by a newer switch.
    private var pendingShow: DispatchWorkItem?
    /// The sidebar's order under "Like Stage Manager" (in memory: window IDs don't survive a
    /// relaunch of the apps anyway).
    private var stripOrder: [UInt32] = []
    /// Polls for the mouse release while the user drags or resizes the active window.
    private var releaseWatch: Timer?
    /// The next check of the active window's frame after a correction.
    private var pendingCheck: DispatchWorkItem?
    /// The window the last click switch left (debug hook "prev").
    private var lastOutgoing: UInt32?
    /// Window IDs seen by the last `windowsChanged`, to spot new ones.
    private var knownIDs = Set<UInt32>()
    nonisolated(unsafe) private var desktopClicks: Any?
    /// The window the last fold put away, restored by the next click on the desktop.
    private var foldedID: UInt32?

    private static func nearlyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }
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
        tracker.onGeometryChange = { [weak self] id in self?.geometryChanged(id) }
        thumbnails.onUpdate = { [weak self] id in
            guard let self else { return }
            sidebar.setThumbnail(id, thumbnails.cache[id]?.layerContents)
        }
        sidebar.onClick = { [weak self] id in self?.activate(id) }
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
            guard let self, let id = activeID else { return }
            Task { await thumbnails.refresh(id, ifOlderThan: 1) }
        }
        // Development hook, off unless `defaults write dev.onewindow.app debugHooks -bool true`:
        // a distributed notification "dev.onewindow.debug.switch" with object "N" acts like a
        // click on the N-th sidebar tile (1-based), so switches can be driven and measured from
        // a shell.
        if UserDefaults.standard.bool(forKey: "debugHooks") {
            // Object "N" or "N|/dir": with a directory, screenshots of the whole display are
            // saved there at fixed moments of the switch (to judge the animation by its look).
            DistributedNotificationCenter.default().addObserver(forName: .init("dev.onewindow.debug.switch"), object: nil, queue: .main) { [weak self] n in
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
    }

    func start() {
        guard !running else { return }
        running = true
        tracker.start()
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
        running = false
        sidebar.setFrame(nil, vertical: true)
        for pid in hiddenByUs { NSRunningApplication(processIdentifier: pid)?.unhide() }
        for id in putAwayByUs { tracker.windows[id]?.bringBack() }
        hiddenByUs = []; putAwayByUs = []
        if let id = activeID { tracker.windows[id]?.bringBack() }
    }

    var isRunning: Bool { running }

    // MARK: - Switching

    /// Sidebar click. Also re-focuses the active window: a click on the sidebar must never leave
    /// the keyboard focus there.
    ///
    /// Animated (unless animations are off): the pictures are put over the windows first, the
    /// sidebar is re-laid out under them, then the real windows change and the pictures fly.
    private func activate(_ id: UInt32) {
        guard running, let w = tracker.windows[id] else {
            perfLog.notice("click ignored: running=\(self.running) known=\(self.tracker.windows[id] != nil)")
            return
        }
        let t0 = ContinuousClock.now
        clicked = (id, t0)
        if id == activeID && w.isVisible {
            w.bringBack(); return
        }

        let duration = store.settings.animationSpeed.duration
        sidebar.revealAllTiles()   // an interrupted switch may have left one empty
        let incomingImage = picture(id)
        let incomingFrom = sidebar.tileFrame(id, fitting: incomingImage.map { CGSize(width: $0.width, height: $0.height) })
        let outgoing = activeID.flatMap { tracker.windows[$0] }
        lastOutgoing = outgoing?.windowID
        perfLog.notice("click on \(id) (\(w.appName, privacy: .public)), leaving \(outgoing?.windowID ?? 0)")
        // Model + sidebar, no window touched yet; tiles slide to their new places.
        beginSwitch(to: id, springSpeed: duration > 0 ? store.settings.animationSpeed.speed : nil)

        var flights: [SwitchAnimator.Flight] = []
        if let o = outgoing {
            perfLog.debug("outgoing \(o.windowID): visible=\(o.isVisible) frame=\(o.knownFrame != nil) tile=\(self.sidebar.tileFrame(o.windowID) != nil) picture=\(self.picture(o.windowID) != nil)")
        }
        if duration > 0, let from = incomingFrom, let image = incomingImage {
            if let o = outgoing, o.isVisible, let oFrom = o.knownFrame, let oImage = picture(o.windowID),
               let oTo = sidebar.tileFrame(o.windowID, fitting: CGSize(width: oImage.width, height: oImage.height)) {
                // Ends exactly as the tile will draw it: same rect, corners, no shadow.
                flights.append(.init(image: oImage, from: oFrom, to: oTo,
                                     fromRadius: 0, toRadius: SidebarPanel.tileCornerRadius, fromShadow: 0.35, toShadow: 0))
            }
            flights.append(.init(image: image, from: from, to: targetFrame(for: w),
                                 fromRadius: SidebarPanel.tileCornerRadius, toRadius: 0, fromShadow: 0, toShadow: 0.35))
        }
        pendingShow?.cancel()
        perfLog.debug("""
            flights: incoming from \(String(describing: incomingFrom), privacy: .public) to \(String(describing: self.targetFrame(for: w)), privacy: .public); \
            outgoing to tile \(String(describing: outgoing.flatMap { self.sidebar.tileFrame($0.windowID) }), privacy: .public); \
            sidebar \(String(describing: self.layout.sidebar), privacy: .public); \
            clicked \(id) outgoing \(outgoing?.windowID ?? 0) tiles now \(self.sidebar.debugTileFrames, privacy: .public)
            """)
        guard !flights.isEmpty else {
            w.bringBack()
            finishSwitch(to: id, outgoing: outgoing?.windowID, started: t0)
            perfLog.notice("click switch handled in \((ContinuousClock.now - t0).ms) ms (\(w.appName, privacy: .public))")
            return
        }
        // The outgoing window's tile stays empty until its picture lands in it.
        let outgoingTile = flights.count > 1 ? outgoing?.windowID : nil
        if let t = outgoingTile { sidebar.setTileHidden(t, true) }
        animator.play(flights, speed: store.settings.animationSpeed.speed) {}
        let handover = SwitchAnimator.handover(speed: store.settings.animationSpeed.speed)
        // The outgoing window is under its picture now: put it away at once.
        if let o = outgoing { putAway(o) }
        // Show the real window just before its picture lands (Stage Manager holds it back too;
        // shown at once it would pop up full size behind the growing picture).
        let show = DispatchWorkItem { [weak self] in
            guard let self, activeID == id, let w = tracker.windows[id] else { return }
            w.bringBack()
            finishSwitch(to: id, outgoing: outgoing?.windowID, started: t0)
            // The real window is under its picture now; drop the pictures once the spring is
            // within a pixel of the end, so nothing visibly snaps.
            DispatchQueue.main.asyncAfter(deadline: .now() + handover.done - handover.show) { [weak self] in
                guard let self, activeID == id else { return }
                // Tile first, then drop the pictures, in one transaction: no empty frame between.
                CATransaction.begin()
                if let t = outgoingTile { sidebar.setTileHidden(t, false) }
                animator.clear()
                CATransaction.commit()
                perfLog.notice("landed after \((ContinuousClock.now - t0).ms) ms (animated); window really at \(String(describing: self.tracker.windows[id]?.liveFrame), privacy: .public)")
            }
        }
        pendingShow = show
        DispatchQueue.main.asyncAfter(deadline: .now() + handover.show, execute: show)
    }

    /// Desktop shown: the active window folds into its tile (animated) and is put away; no window
    /// is active until the user picks one. Finder gets the focus, as for a desktop click.
    ///
    /// A second click with nothing active brings the folded window back (Stage Manager does too).
    private func fold() {
        guard running else { return }
        if activeID == nil {
            if let back = foldedID, tracker.windows[back] != nil { activate(back) }
            return
        }
        guard let id = activeID, let w = tracker.windows[id] else { return }
        let t0 = ContinuousClock.now
        animator.clear()
        pendingShow?.cancel()
        sidebar.revealAllTiles()
        // Hiding the app hands focus to the next one, whose window would then become active:
        // ignore focus reports for a moment (no window is "clicked").
        clicked = (0, t0)
        let image = picture(id)
        let from = w.knownFrame
        if store.settings.ordering == .stageManager { stripOrder = WindowSorting.fold(id, in: stripOrder) }
        activeID = nil
        foldedID = id
        let speed = store.settings.animationSpeed.speed
        relayoutSidebar(springSpeed: speed > 0 ? speed : nil)
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            SelfActivation.activate()
            finder.activate(from: .current)
        }
        if speed > 0, let image, let from, w.isVisible,
           let to = sidebar.tileFrame(id, fitting: CGSize(width: image.width, height: image.height)) {
            sidebar.setTileHidden(id, true)
            animator.play([.init(image: image, from: from, to: to, fromRadius: 0, toRadius: SidebarPanel.tileCornerRadius,
                                 fromShadow: 0.35, toShadow: 0)], speed: speed) {}
            let done = SwitchAnimator.handover(speed: speed).done
            DispatchQueue.main.asyncAfter(deadline: .now() + done) { [weak self] in
                guard let self, activeID == nil else { return }
                CATransaction.begin()
                sidebar.setTileHidden(id, false)
                animator.clear()
                CATransaction.commit()
            }
        }
        putAway(w)
        perfLog.notice("folded the active window in \((ContinuousClock.now - t0).ms) ms")
        Task { await thumbnails.refresh(id, ifOlderThan: ThumbnailService.fresh) }
    }

    /// Focus changed by any means (⌘Tab, Dock, an app raising itself, our own activate).
    /// Not animated: macOS has already brought the window forward.
    private func focused(_ id: UInt32) {
        guard running, id != activeID else { return }
        // During an animated switch the outgoing app is hidden before the target is shown, so
        // macOS briefly focuses something else (often Finder): ignore it until the switch lands.
        let grace = Duration.milliseconds(700) + .seconds(store.settings.animationSpeed.duration)
        if let c = clicked, c.id != id, ContinuousClock.now - c.at < grace {
            perfLog.notice("ignored stale focus report right after a click")
            return
        }
        let t0 = ContinuousClock.now
        animator.clear()
        pendingShow?.cancel()
        let outgoing = activeID
        // Our own windows can have been put away by a rescan racing their key-window event.
        if let w = tracker.windows[id], w.isOwn, !w.isVisible { w.bringBack() }
        beginSwitch(to: id)
        finishSwitch(to: id, outgoing: outgoing, started: t0)
        perfLog.notice("focus switch: \((ContinuousClock.now - t0).ms) ms")
    }

    /// The model and the sidebar: `id` becomes active (highlight, order). No window is touched.
    private func beginSwitch(to id: UInt32, springSpeed: Double? = nil) {
        if store.settings.ordering == .stageManager {
            stripOrder = WindowSorting.swapIn(activeID, for: id, in: stripOrder)
        }
        activeID = id
        foldedID = nil
        shownAt = Date()
        tracker.markShown(id)
        if let pid = tracker.windows[id]?.pid { hiddenByUs.remove(pid) }
        putAwayByUs.remove(id)
        tracker.noteActivated(id)
        relayoutSidebar(springSpeed: springSpeed)
    }

    /// The windows: place the new active one; put the outgoing one away once the new app is
    /// frontmost; refresh pictures that are stale. Nothing here blocks the click.
    private func finishSwitch(to id: UInt32, outgoing: UInt32?, started: ContinuousClock.Instant) {
        placeActive()
        let targetPID = tracker.windows[id]?.pid
        Task {
            // Measure what the user sees: when the window is really on screen.
            for _ in 0..<100 {
                if Self.isOnScreen(id) { perfLog.notice("on screen after \((ContinuousClock.now - started).ms) ms"); break }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        if let outgoing, outgoing != id {
            Task {
                // Hiding the frontmost app hands focus to the next app in line (often Finder), so
                // wait until the clicked window's app has really become frontmost.
                if let targetPID { await waitUntilFrontmost(targetPID) }
                guard running, activeID != outgoing, let w = tracker.windows[outgoing] else { return }
                putAway(w)   // regardless of cached flags: hiding a hidden app is a no-op
                // If focus still slipped away, put it back on the active window.
                if let a = activeID, let aw = tracker.windows[a], NSWorkspace.shared.frontmostApplication?.processIdentifier != aw.pid {
                    aw.bringBack()
                    perfLog.notice("re-asserted focus after put away")
                }
                perfLog.notice("outgoing put away after \((ContinuousClock.now - started).ms) ms")
                // Its thumbnail: the window server captures hidden windows too, so this needn't
                // run before the hide. Skipped when the sidebar-enter capture is recent.
                await thumbnails.refresh(outgoing, ifOlderThan: ThumbnailService.fresh)
            }
        }
        // Refresh the new window's picture once it has settled.
        pendingActiveSnapshot?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in await self?.thumbnails.refresh(id) }
        }
        pendingActiveSnapshot = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// The best picture of a window for the animation: the large one, else the thumbnail.
    private func picture(_ id: UInt32) -> CGImage? {
        if let big = thumbnails.largePicture(id) { return big }
        if case .image(let i)? = thumbnails.cache[id] { return i }
        return nil
    }

    private func waitUntilFrontmost(_ pid: pid_t) async {
        for _ in 0..<60 {   // up to ~0.6 s
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        perfLog.notice("app \(pid) never became frontmost")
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
        // Finder is never hidden: it owns the Desktop (stage-manager learned the same).
        // Menu-bar (agent) apps can't be hidden: macOS ignores hide() for them, so their
        // windows (Wicher's Settings) are minimized like any single window.
        let app = NSRunningApplication(processIdentifier: w.pid)
        if w.pid == activePID || w.isOwn || w.bundleID == "com.apple.finder" || app?.activationPolicy != .regular {
            w.putAway()
            tracker.markPutAway(w.windowID)
            putAwayByUs.insert(w.windowID)
        } else {
            app?.hide()
            tracker.markAppHidden(w.pid)
            hiddenByUs.insert(w.pid)
        }
    }

    /// Pointer on a tile: refresh that window's picture once (it works for hidden and minimized
    /// windows too). Black frames are ignored and the old picture stays.
    private func hovered(_ id: UInt32) {
        Task { await thumbnails.refresh(id, ifOlderThan: 0.5) }
    }

    private func windowsChanged() {
        // A window that just appeared and has focus (a newly launched app's first window, whose
        // focus notice came before we could see it) becomes the active one.
        let current = Set(tracker.windows.keys)
        let appeared = current.subtracting(knownIDs)
        knownIDs = current
        // Some apps (Safari) report no focused window yet while they start, so any new visible
        // window of the frontmost app counts, the focused one first.
        if !appeared.isEmpty, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            let fresh = appeared.compactMap { tracker.windows[$0] }.filter { $0.pid == front && $0.isVisible }
            let focusedID = tracker.focusedWindowID()
            if let pick = fresh.first(where: { $0.windowID == focusedID }) ?? fresh.first, pick.windowID != activeID {
                self.focused(pick.windowID)
                return
            }
        }
        // The user closed, minimized or hid the active window: follow focus if it landed on a
        // managed window, else bring back the most recently used one (Stage Manager does the same).
        if let id = activeID, tracker.windows[id]?.isVisible != true, Date().timeIntervalSince(shownAt) > 1.5 {
            activeID = nil
            if let focused = tracker.focusedWindowID(), focused != id {
                beginSwitch(to: focused)
                finishSwitch(to: focused, outgoing: nil, started: .now)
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
    ///
    /// Windows of the frontmost app are left alone when it isn't the active window's app: a new
    /// window (or OneWindow's Settings) is listed by a rescan before its focus notification
    /// arrives, and putting it away then would hide the window the user just opened.
    func relayout() {
        guard running else { return }
        placeActive()
        let activePID = activeID.flatMap { tracker.windows[$0]?.pid }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for w in tracker.windows.values where w.windowID != activeID && w.isVisible {
            if w.pid == frontPID && frontPID != activePID { continue }
            putAway(w)
        }
        relayoutSidebar()
    }

    // MARK: - Keeping the sidebar's space free

    /// The active window was moved or resized (a drag, a resize, zoom, macOS tiling, the app).
    /// macOS can't reserve screen space, so the window goes back to the main area ("Keep
    /// maximised"), or, with it off, the user's frame is remembered.
    ///
    /// The correction is immediate once the mouse is up. Some apps (Electron: VS Code, Fastmail)
    /// apply a resize asynchronously and can undo it, so it is then checked at growing intervals
    /// (`checkDelays`) and redone until the frame holds. Notifications during that run (our own
    /// echoes, the app's late resizes) are left to the checks.
    private func geometryChanged(_ id: UInt32) {
        guard running, id == activeID else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            // The user is dragging: drop any running checks and act once the mouse is released.
            pendingCheck?.cancel()
            pendingCheck = nil
            guard releaseWatch == nil else { return }
            releaseWatch = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                    self.releaseWatch?.invalidate()
                    self.releaseWatch = nil
                    self.reconcile(id, check: 0)
                }
            }
            return
        }
        guard pendingCheck == nil else { return }
        reconcile(id, check: 0)
    }

    /// Seconds before each re-check after a correction; after the last one the window is left be.
    private static let checkDelays: [Double] = [0.2, 0.3, 0.4, 0.5, 0.6]

    private func reconcile(_ id: UInt32, check: Int) {
        pendingCheck = nil
        guard running, id == activeID, let w = tracker.windows[id], let live = w.liveFrame?.integral else { return }
        guard store.settings.keepMainWindowMaximised else {
            tracker.setKnownFrame(id, live)
            return
        }
        let target = targetFrame(for: w)
        // Some windows settle a point off (Finder takes 1009 of 1010): close enough.
        if Self.nearlyEqual(live, target) { tracker.setKnownFrame(id, live); return }
        guard check < Self.checkDelays.count else {
            perfLog.notice("the active window doesn't take the main area's frame; leaving it at \(String(describing: live), privacy: .public)")
            tracker.setKnownFrame(id, live)
            return
        }
        // Set before the frame: our own windows report the change synchronously.
        let item = DispatchWorkItem { [weak self] in self?.reconcile(id, check: check + 1) }
        pendingCheck = item
        w.setFrame(target)
        tracker.setKnownFrame(id, target)
        perfLog.notice("put the active window back in the main area (check \(check), was \(String(describing: live), privacy: .public))")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.checkDelays[check], execute: item)
    }

    /// Where `w` goes in the content area: filling it, or (with "Keep maximised" off) its own
    /// frame moved or shrunk just enough to fit.
    private func targetFrame(for w: ManagedWindow) -> CGRect {
        let s = store.settings
        layout = LayoutEngine.layout(screen: ScreenGeometry.usableArea, display: ScreenGeometry.displayArea, settings: s)
        if !s.keepMainWindowMaximised, let known = w.knownFrame {
            return LayoutEngine.fit(known, into: layout.content, resizable: w.isResizable)
        }
        let size = w.knownFrame?.size ?? layout.content.size
        return LayoutEngine.windowFrame(content: layout.content, windowSize: size, resizable: w.isResizable)
    }

    /// Places the active window from its cached frame; no AX read on the hot path.
    private func placeActive() {
        layout = LayoutEngine.layout(screen: ScreenGeometry.usableArea, display: ScreenGeometry.displayArea, settings: store.settings)
        guard let id = activeID, let w = tracker.windows[id] else { return }
        let target = targetFrame(for: w)
        if w.knownFrame.map({ !Self.nearlyEqual($0.integral, target) }) ?? true {
            w.setFrame(target)
            tracker.setKnownFrame(id, target)
        }
    }

    private func relayoutSidebar(springSpeed: Double? = nil) {
        let s = store.settings
        sidebar.setFrame(layout.sidebar, vertical: s.sidebarPosition.isVertical)
        // Like Stage Manager, the active window has no tile.
        let listed = tracker.windows.values.filter { $0.windowID != activeID }
        let ordered = WindowSorting.sorted(Array(listed), by: s.ordering, stripOrder: stripOrder)
        if s.ordering == .stageManager { stripOrder = ordered.map(\.windowID) }
        let models = ordered.map { w in
            TileModel(windowID: w.windowID, title: w.displayTitle,
                      icon: s.showAppIcons ? AppIcons.icon(for: w.pid) : nil,
                      isActive: w.windowID == activeID, note: nil)
        }
        let aspect = layout.content.height > 0 ? layout.content.width / layout.content.height : 1.6
        sidebar.update(models, padding: s.sidebarPadding, gap: s.tileGap, aspect: aspect, covered: layout.covered,
                       springSpeed: springSpeed) { [thumbnails] id in thumbnails.cache[id]?.layerContents }
        // TODO: notification badges (reuse Wicher's DockBadges) when s.showBadges.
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

/// Development only: full-display screenshots at moments after a debug-triggered switch.
@MainActor enum DebugShots {
    static func schedule(into dir: String, at times: [Double]) {
        let start = Date()
        for t in times {
            Task {
                try? await Task.sleep(for: .milliseconds(Int(t * 1000)))
                guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                      let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { return }
                let cfg = SCStreamConfiguration()
                cfg.width = display.width; cfg.height = display.height; cfg.showsCursor = false
                guard let image = try? await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg) else { return }
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let url = URL(fileURLWithPath: dir).appendingPathComponent(String(format: "shot-%04d.png", ms))
                guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
                CGImageDestinationAddImage(dest, image, nil)
                CGImageDestinationFinalize(dest)
            }
        }
    }
}

/// Whether a screen point (AppKit coordinates) is on the bare desktop: the topmost window there
/// is Finder's desktop, below every normal window, and the point isn't on an icon.
@MainActor enum DesktopHit {
    static func isDesktop(at point: NSPoint) -> Bool {
        let ax = ScreenGeometry.toAX(CGRect(origin: point, size: .zero)).origin
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        for info in list {
            guard let b = info[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b),
                  r.contains(ax), (info[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            // The Dock keeps a transparent full-screen window above everything: not a target.
            if layer > 0, let screen = ScreenGeometry.primary, r.size == screen.frame.size { continue }
            return layer < 0 && (info[kCGWindowOwnerName as String] as? String) == "Finder" && isWallpaper(ax)
        }
        return false
    }

    /// The bare wallpaper, from AX: Finder's desktop group (subrole AXDesktop). Desktop icons
    /// (their image and label) and Dock icons, which the Dock's full-screen window hides from the
    /// window list above, are other elements.
    private static func isWallpaper(_ ax: CGPoint) -> Bool {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(ax.x), Float(ax.y), &element) == .success,
              let element else { return false }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        return subrole as? String == "AXDesktop"
    }
}
