import AppKit
import os
import ScreenCaptureKit
import ImageIO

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
        didSet { if let id = activeID, let w = tracker.windows[id] { activePID = w.pid } }
    }
    /// The app of the window that was active last; still known once that window is closed.
    private var activePID: pid_t?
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
    private let dockBadges = DockBadges()
    private var pictureRefresh: [UInt32: DispatchWorkItem] = [:]
    /// The width a window took when asked for a width (see `takesHalf`).
    var triedWidths: [UInt32: (asked: CGFloat, got: CGFloat)] = [:]
    /// With "Keep maximised" off: a window's own frame from before it joined a pair.
    var soloFrames: [UInt32: CGRect] = [:]
    var layout = Layout(sidebar: nil, content: .zero)
    var running = false
    private var pendingActiveSnapshot: DispatchWorkItem?
    /// The delayed show of an animated switch; cancelled by a newer switch.
    private var pendingShow: DispatchWorkItem?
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
    private var releaseWatch: Timer?
    /// Runs while a setting is being changed with the mouse button down (see `settingsChanged`).
    private var settingsRelease: Timer?
    /// The next check of each active window's frame after a correction.
    private var pendingChecks: [UInt32: DispatchWorkItem] = [:]
    /// The window the last click switch left (debug hook "prev").
    private var lastOutgoing: UInt32?
    /// Window IDs seen by the last `windowsChanged`, to spot new ones.
    private var knownIDs = Set<UInt32>()
    nonisolated(unsafe) private var desktopClicks: Any?
    /// The window the last fold put away, restored by the next click on the desktop.
    var foldedID: UInt32?

    static func nearlyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }
    /// Apps we hid and windows we put away, restored on pause/quit. Saved as they change
    /// (`PutAwayRecord`), so the next run can restore them after a crash.
    private var hiddenByUs = Set<pid_t>() { didSet { if hiddenByUs != oldValue { saveRecord() } } }
    private var putAwayByUs = Set<UInt32>() { didSet { if putAwayByUs != oldValue { saveRecord() } } }
    /// Bundle IDs of the apps in `hiddenByUs`, for the record.
    private var hiddenBundleIDs: [pid_t: String] = [:]

    private func saveRecord() {
        var apps: [Int32: String] = [:]
        for pid in hiddenByUs { apps[pid] = hiddenBundleIDs[pid] ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "" }
        PutAwayRecord(apps: apps, windows: putAwayByUs).save()
    }

    /// Takes over what a run that ended without restoring it (a crash) left hidden or put away,
    /// so Pause and Quit put it back too. Read before anything is hidden, so it holds only that run's.
    private func adoptPreviousRecord() {
        let record = PutAwayRecord.load()
        guard !record.isEmpty else { return }
        var running: [Int32: String] = [:]
        for app in NSWorkspace.shared.runningApplications { if let id = app.bundleIdentifier { running[app.processIdentifier] = id } }
        let valid = record.stillValid(running: running, windows: Set(tracker.windows.keys))
        perfLog.notice("previous run left \(valid.apps.count) apps hidden, \(valid.windows.count) windows put away")
        for (pid, id) in valid.apps { hiddenBundleIDs[pid] = id }
        hiddenByUs.formUnion(valid.apps.keys)
        putAwayByUs.formUnion(valid.windows)
    }
    /// When we last showed the active window ourselves: until the apps confirm, a rescan may still
    /// read it as hidden, which must not be mistaken for the user hiding it.
    private var shownAt = Date.distantPast
    /// The window the user just clicked and when. For a moment afterwards the previous app is
    /// still frontmost and its focus notifications must not switch back.
    var clicked: (id: UInt32, at: ContinuousClock.Instant)?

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
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: check)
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
        dockBadges.stop()
        sidebar.setFrame(nil, vertical: true)
        for pid in hiddenByUs { NSRunningApplication(processIdentifier: pid)?.unhide() }
        for id in putAwayByUs { tracker.windows[id]?.bringBack() }
        hiddenByUs = []; putAwayByUs = []; hiddenBundleIDs = [:]
        for id in activeIDs where id != activeID { tracker.windows[id]?.show() }
        if let id = activeID { tracker.windows[id]?.bringBack() }
    }

    var isRunning: Bool { running }

    // MARK: - Switching

    /// Sidebar click. Also re-focuses the active window: a click on the sidebar must never leave
    /// the keyboard focus there.
    ///
    /// Animated (unless animations are off): the pictures are put over the windows first, the
    /// sidebar is re-laid out under them, then the real windows change and the pictures fly.
    ///
    /// For a pair, `id` is either of its windows; the one used last gets the focus.
    /// - Parameter from: where its picture flies from, if not from its tile (dropped there).
    func activate(_ id: UInt32, from: CGRect? = nil) {
        guard running, drag == nil, tracker.windows[id] != nil else {
            perfLog.notice("click ignored: running=\(self.running) known=\(self.tracker.windows[id] != nil)")
            return
        }
        let t0 = ContinuousClock.now
        let incoming = pairs.members(with: id).filter { tracker.windows[$0] != nil }
        let id = incoming.max { tracker.windows[$0]!.lastActivated < tracker.windows[$1]!.lastActivated } ?? id
        guard let w = tracker.windows[id] else { return }
        clicked = (id, t0)
        if activeIDs.contains(id) && w.isVisible {
            activeID = id
            w.bringBack(); return
        }

        sidebar.revealAllTiles()   // an interrupted switch may have left one empty
        // A dragged pair: each window's picture starts from its half.
        func start(_ member: UInt32) -> CGRect? {
            guard let from, incoming.count == 2 else { return from }
            return LayoutEngine.half(of: from, member == incoming[0] ? .left : .right, gap: 0)
        }
        let arriving = incoming.map { member -> Arrival in
            let image = picture(member)
            return Arrival(id: member, image: image,
                           from: start(member) ?? sidebar.tileFrame(member, fitting: image.map { CGSize(width: $0.width, height: $0.height) }, asShown: true))
        }
        let leaving = activeIDs
        lastOutgoing = activeID
        perfLog.notice("click on \(id) (\(w.appName, privacy: .public)), leaving \(leaving, privacy: .public)")
        // Model + sidebar, no window touched yet; tiles slide to their new places.
        beginSwitch(to: id, springSpeed: springSpeed)
        transition(to: id, arriving: arriving, leaving: leaving, started: t0)
    }

    /// The tiles' spring speed, nil with animations off.
    var springSpeed: Double? {
        let speed = store.settings.animationSpeed.speed
        return speed > 0 ? speed : nil
    }

    /// A window about to appear in the main area: its picture and where that flies from.
    struct Arrival { let id: UInt32; let image: CGImage?; let from: CGRect? }

    /// Flies the pictures and changes the real windows. The model and the sidebar already show the result.
    func transition(to id: UInt32, arriving: [Arrival], leaving: [UInt32], started t0: ContinuousClock.Instant) {
        let ids = arriving.map(\.id)
        var flights: [SwitchAnimator.Flight] = []
        /// The outgoing windows' tiles stay empty until their pictures land in them.
        var landing: [UInt32] = []
        if springSpeed != nil, arriving.allSatisfy({ $0.image != nil && $0.from != nil }) {
            for out in leaving {
                guard let o = tracker.windows[out], o.isVisible, let oFrom = o.knownFrame, let oImage = picture(out),
                      let oTo = sidebar.tileFrame(out, fitting: CGSize(width: oImage.width, height: oImage.height)) else { continue }
                // Ends exactly as the tile will draw it: same rect, corners, no shadow.
                flights.append(.init(image: oImage, from: oFrom, to: oTo,
                                     fromRadius: 0, toRadius: SidebarPanel.tileCornerRadius, fromShadow: 0.35, toShadow: 0))
                if !showsActive { landing.append(out) }   // else its tile has been there all along
            }
            for a in arriving {
                guard let w = tracker.windows[a.id], let image = a.image, let from = a.from else { continue }
                flights.append(.init(image: image, from: from, to: targetFrame(for: w),
                                     fromRadius: SidebarPanel.tileCornerRadius, toRadius: 0, fromShadow: 0, toShadow: 0.35))
            }
        }
        pendingShow?.cancel()
        pendingShow = nil
        perfLog.debug("\(flights.count) flights; sidebar \(String(describing: self.layout.sidebar), privacy: .public); tiles now \(self.sidebar.debugTileFrames, privacy: .public)")
        guard !flights.isEmpty else {
            animator.clear()
            bringBack(ids, focusing: id)
            finishSwitch(to: id, outgoing: leaving, started: t0)
            perfLog.notice("click switch handled in \((ContinuousClock.now - t0).ms) ms")
            return
        }
        for t in landing { sidebar.setTileHidden(t, true) }
        let speed = store.settings.animationSpeed.speed
        animator.play(flights, speed: speed) {}
        let handover = SwitchAnimator.handover(speed: speed)
        // The outgoing windows are under their pictures now: put them away at once.
        for out in leaving { if let o = tracker.windows[out] { putAway(o) } }
        // Show the real window just before its picture lands (Stage Manager holds it back too;
        // shown at once it would pop up full size behind the growing picture).
        let show = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pendingShow = nil
            guard activeIDs.contains(id), tracker.windows[id] != nil else { return }
            bringBack(ids, focusing: id)
            finishSwitch(to: id, outgoing: leaving, started: t0)
            // The real window is under its picture now; drop the pictures once the spring is
            // within a pixel of the end, so nothing visibly snaps.
            clearFlights(after: handover.done - handover.show, revealing: landing) { [weak self] in
                perfLog.notice("landed after \((ContinuousClock.now - t0).ms) ms (animated); window really at \(String(describing: self?.tracker.windows[id]?.liveFrame), privacy: .public)")
            }
        }
        pendingShow = show
        DispatchQueue.main.asyncAfter(deadline: .now() + handover.show, execute: show)
    }

    /// Drops the pictures that are flying now, unless others have replaced them by then.
    func clearFlights(after delay: Double, revealing landing: [UInt32], then done: (() -> Void)? = nil) {
        let flying = animator.generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, animator.generation == flying else { return }
            // Tiles first, then drop the pictures, in one transaction: no empty frame between.
            CATransaction.begin()
            for t in landing { sidebar.setTileHidden(t, false) }
            animator.clear()
            CATransaction.commit()
            done?()
        }
    }

    /// Shows the real windows `ids`, focusing `id`. The other window of a pair comes first, so the
    /// focus ends up right.
    private func bringBack(_ ids: [UInt32], focusing id: UInt32) {
        for other in ids where other != id { tracker.windows[other]?.show() }
        tracker.windows[id]?.bringBack()
        keepFocus(on: id)
    }

    /// Un-minimizing the other window of a pair from the **same app** takes the focus a moment
    /// later (measured 4 of 4 times): give it back.
    private func keepFocus(on id: UInt32) {
        guard let pair = pairs.pair(of: id), let pid = tracker.windows[id]?.pid,
              tracker.windows[pair.other(than: id)]?.pid == pid else { return }
        for delay in [0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, running, drag == nil, activeID == id, clicked?.id == id else { return }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { tracker.windows[id]?.refocus() }
            }
        }
    }

    /// Runs a switch's delayed show now, so a drag starts from settled windows.
    func landPendingSwitch() {
        guard let show = pendingShow else { return }
        show.perform()
        show.cancel()
    }

    /// Desktop shown: the active window folds into its tile (animated) and is put away; no window
    /// is active until the user picks one. Finder gets the focus, as for a desktop click.
    ///
    /// A second click with nothing active brings the folded window back (Stage Manager does too).
    ///
    /// - Parameters:
    ///   - from: where the picture flies from, if not from the window (dragged into the sidebar).
    ///   - slot: its place in the strip; nil puts it on top.
    func fold(from: CGRect? = nil, slot: Int = 0) {
        guard running, drag == nil else { return }
        if activeID == nil {
            if let back = foldedID, tracker.windows[back] != nil { activate(back) }
            return
        }
        guard let id = activeID, tracker.windows[id] != nil else { return }
        let t0 = ContinuousClock.now
        let leaving = activeIDs
        animator.clear()
        pendingShow?.cancel()
        pendingShow = nil
        sidebar.revealAllTiles()
        // Hiding the app hands focus to the next one, whose window would then become active:
        // ignore focus reports for a moment (no window is "clicked").
        clicked = (0, t0)
        if store.settings.ordering == .stageManager, from != nil || !showsActive {
            stripOrder = WindowSorting.insert(pairs.tileID(of: id), at: slot, in: stripOrder)
        }
        if isManual, from != nil { placeInManualOrder(leaving, at: slot) }   // dragged there
        activeID = nil
        foldedID = id
        relayoutSidebar(springSpeed: springSpeed)
        activateFinder()
        var flights: [SwitchAnimator.Flight] = []
        for out in leaving {
            guard springSpeed != nil, let w = tracker.windows[out], w.isVisible, let image = picture(out), let start = from ?? w.knownFrame,
                  let to = sidebar.tileFrame(out, fitting: CGSize(width: image.width, height: image.height), asShown: showsActive) else { continue }
            if !showsActive { sidebar.setTileHidden(out, true) }
            flights.append(.init(image: image, from: start, to: to, fromRadius: from == nil ? 0 : SidebarPanel.tileCornerRadius,
                                 toRadius: SidebarPanel.tileCornerRadius, fromShadow: 0.35, toShadow: 0))
        }
        if !flights.isEmpty {
            let speed = store.settings.animationSpeed.speed
            animator.play(flights, speed: speed) {}
            clearFlights(after: SwitchAnimator.handover(speed: speed).done, revealing: leaving)
        }
        for out in leaving { if let w = tracker.windows[out] { putAway(w) } }
        perfLog.notice("folded the active window in \((ContinuousClock.now - t0).ms) ms")
        for out in leaving { Task { await thumbnails.refresh(out, ifOlderThan: ThumbnailService.fresh) } }
    }

    func activateFinder() {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
        SelfActivation.activate()
        finder.activate(from: .current)
    }

    /// Focus changed by any means (⌘Tab, Dock, an app raising itself, our own activate).
    /// Not animated: macOS has already brought the window forward.
    private func focused(_ id: UInt32) {
        guard running, drag == nil, id != activeID else { return }
        // During an animated switch the outgoing app is hidden before the target is shown, so
        // macOS briefly focuses something else (often Finder): ignore it until the switch lands.
        if graceLeft(for: id) != nil {
            perfLog.notice("ignored stale focus report right after a click")
            return
        }
        // The other window of the active pair: only the focus moves.
        if activeIDs.contains(id) {
            activeID = id
            tracker.noteActivated(id)
            return
        }
        let t0 = ContinuousClock.now
        animator.clear()
        pendingShow?.cancel()
        pendingShow = nil
        sidebar.revealAllTiles()
        let outgoing = activeIDs
        // Our own windows can have been put away by a rescan racing their key-window event.
        if let w = tracker.windows[id], w.isOwn, !w.isVisible { w.bringBack() }
        beginSwitch(to: id)
        showPartner(of: id)
        finishSwitch(to: id, outgoing: outgoing, started: t0)
        perfLog.notice("focus switch: \((ContinuousClock.now - t0).ms) ms")
    }

    private static func justLaunched(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.launchDate.map { $0.timeIntervalSinceNow > -3 } ?? false
    }

    /// How much longer focus reports for `id` count as leftovers of the last click; nil if they don't.
    private func graceLeft(for id: UInt32) -> Duration? {
        guard let c = clicked, c.id != id else { return nil }
        let left = .milliseconds(700) + .seconds(store.settings.animationSpeed.duration) - (ContinuousClock.now - c.at)
        return left > .zero ? left : nil
    }

    /// A new window of the frontmost app becomes the active one, also right after a click, when
    /// focus reports are ignored: it is only reported once, so ignoring it would leave it
    /// unmanaged on screen.
    private func newWindowFocused(_ id: UInt32) {
        guard let left = graceLeft(for: id) else { focused(id); return }
        // An app that has no part in the switch was opened just now.
        let pid = tracker.windows[id]?.pid
        let switching = [clicked?.id, foldedID ?? lastOutgoing].compactMap { $0.flatMap { tracker.windows[$0]?.pid } }
        if let pid, !switching.contains(pid) {
            perfLog.notice("new window \(id) during a switch: taking over")
            clicked = (id, .now)
            focused(id)
            return
        }
        // One of the two apps being switched: who has the focus is clear once the switch is over.
        Task {
            try? await Task.sleep(for: left)
            guard running, drag == nil, id != activeID, let w = tracker.windows[id], w.isVisible else { return }
            if tracker.focusedWindowID() == id { focused(id) } else { relayout() }
        }
    }

    /// macOS focused one window of a pair (⌘Tab, Dock): the other one comes along.
    private func showPartner(of id: UInt32) {
        guard let pair = pairs.pair(of: id) else { return }
        // Its focus reports must not count as the user's choice.
        clicked = (id, .now)
        tracker.windows[pair.other(than: id)]?.show()
        keepFocus(on: id)
    }

    /// The model and the sidebar: `id` (with its pair) becomes active. No window is touched.
    private func beginSwitch(to id: UInt32, springSpeed: Double? = nil) {
        if store.settings.ordering == .stageManager, !showsActive {
            stripOrder = WindowSorting.swapIn(activeID.map(pairs.tileID), for: pairs.tileID(of: id), in: stripOrder)
        }
        markActive(id)
        relayoutSidebar(springSpeed: springSpeed)
    }

    /// `id` (with its pair) is what the main area shows now.
    func markActive(_ id: UInt32) {
        activeID = id
        foldedID = nil
        shownAt = Date()
        for member in activeIDs.filter({ $0 != id }) + [id] {   // the focused one last: most recent
            tracker.markShown(member)
            thumbnails.willShow(member, grouped: pairs.pair(of: member) != nil)
            if let pid = tracker.windows[member]?.pid { hiddenByUs.remove(pid) }
            putAwayByUs.remove(member)
            tracker.noteActivated(member)
        }
    }

    /// The windows: place the new active one; put the outgoing one away once the new app is
    /// frontmost; refresh pictures that are stale. Nothing here blocks the click.
    private func finishSwitch(to id: UInt32, outgoing: [UInt32], started: ContinuousClock.Instant) {
        placeActive()
        let targetPID = tracker.windows[id]?.pid
        Task {
            // Measure what the user sees: when the window is really on screen.
            for _ in 0..<100 {
                if Self.isOnScreen(id) { perfLog.notice("on screen after \((ContinuousClock.now - started).ms) ms"); break }
                try? await Task.sleep(for: .milliseconds(5))
            }
            // Placing it relied on the cached frame: check where it really is.
            guard activeIDs.contains(id) else { return }
            for member in activeIDs where !slider.isMoving(member) && pendingChecks[member] == nil { reconcile(member, check: 0) }
        }
        let outgoing = outgoing.filter { !activeIDs.contains($0) }
        // Also with nothing to put away but the app's own other windows (the main area was empty).
        Task {
            // Hiding the frontmost app hands focus to the next app in line (often Finder), so
            // wait until the clicked window's app has really become frontmost.
            if let targetPID { await waitUntilFrontmost(targetPID) }
            guard running else { return }
            guard drag == nil else { changedDuringDrag = true; return }
            for out in outgoing where !activeIDs.contains(out) {
                if let w = tracker.windows[out] { putAway(w) }   // regardless of cached flags: hiding a hidden app is a no-op
            }
            // Unhiding an app shows all its windows, and a launching one may open several.
            putAwaySiblings()
            // If focus still slipped away, put it back on the active window.
            if let a = activeID, let aw = tracker.windows[a], NSWorkspace.shared.frontmostApplication?.processIdentifier != aw.pid {
                aw.bringBack()
                perfLog.notice("re-asserted focus after put away")
            }
            perfLog.notice("outgoing put away after \((ContinuousClock.now - started).ms) ms")
            // Its thumbnail: the window server captures hidden windows too, so this needn't
            // run before the hide. Skipped when the sidebar-enter capture is recent.
            for out in outgoing { await thumbnails.refresh(out, ifOlderThan: ThumbnailService.fresh) }
        }
        // Refresh the new window's picture once it has settled.
        pendingActiveSnapshot?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                for member in self?.activeIDs ?? [] { await self?.thumbnails.refresh(member) }
            }
        }
        pendingActiveSnapshot = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// The best picture of a window for the animation: the large one, else the thumbnail.
    func picture(_ id: UInt32) -> CGImage? {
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
    func putAway(_ w: ManagedWindow) {
        guard !activeIDs.contains(w.windowID) else { return }
        slider.stop(w.windowID)
        if !canHideApp(of: w) {
            w.putAway()
            tracker.markPutAway(w.windowID)
            putAwayByUs.insert(w.windowID)
        } else {
            NSRunningApplication(processIdentifier: w.pid)?.hide()
            tracker.markAppHidden(w.pid)
            hiddenBundleIDs[w.pid] = w.bundleID
            hiddenByUs.insert(w.pid)
        }
    }

    /// Whether `w` can be put away by hiding its app; else it is put away on its own.
    /// Finder is never hidden: it owns the Desktop (stage-manager learned the same).
    /// Menu-bar (agent) apps can't be hidden: macOS ignores hide() for them, so their
    /// windows (Wicher's Settings) are minimized like any single window.
    /// Nor is an app showing a picture-in-picture video (browsers own theirs): it would go too.
    func canHideApp(of w: ManagedWindow) -> Bool {
        let sharesApp = activeIDs.contains { $0 != w.windowID && tracker.windows[$0]?.pid == w.pid }
        return !sharesApp && !w.isOwn && w.bundleID != "com.apple.finder"
            && NSRunningApplication(processIdentifier: w.pid)?.activationPolicy == .regular
            && !Self.showsPictureInPicture(w.pid)
    }

    private static func showsPictureInPicture(_ pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { w in
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid, let layer = w[kCGWindowLayer as String] as? Int,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return WindowFilter.isPictureInPicture(layer: layer, size: frame.size, alpha: w[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// Puts away visible windows of the active windows' apps that aren't active themselves.
    private func putAwaySiblings() {
        let pids = Set(activeIDs.compactMap { tracker.windows[$0]?.pid })
        for w in tracker.windows.values where pids.contains(w.pid) && w.isVisible && !activeIDs.contains(w.windowID) {
            putAway(w)
            if thumbnails.cache[w.windowID] == nil { Task { await thumbnails.refresh(w.windowID) } }
        }
    }

    /// The close button on a tile. The window stays where it is, hidden or minimized, unless it has
    /// something to ask (unsaved changes): then it becomes the active one.
    private func close(_ id: UInt32) {
        guard running, drag == nil, let w = tracker.windows[id] else { return }
        Task {
            let result = await w.close()
            perfLog.notice("close \(id) (\(w.appName, privacy: .public)): \(String(describing: result), privacy: .public)")
            guard running else { return }
            switch result {
            case .noCloseButton: NSSound.beep()
            case .stillOpen: if tracker.windows[id] != nil { activate(id) }
            case .closed:
                let wasActive = activeIDs.contains(id)   // switched to in the meantime
                tracker.markClosed(id)
                if store.settings.quitAppWithLastWindow { quitIfWindowless(w) }
                if wasActive || drag != nil { windowsChanged(); return }
                knownIDs.remove(id)
                dissolveBrokenPairs()
                relayoutSidebar(springSpeed: springSpeed)   // the other tiles slide together
            }
        }
    }

    /// A normal quit: the app may still ask something, or refuse.
    private func quitIfWindowless(_ w: ManagedWindow) {
        guard !w.isOwn, w.bundleID != "com.apple.finder", let app = NSRunningApplication(processIdentifier: w.pid),
              app.activationPolicy == .regular, !Self.showsPictureInPicture(w.pid), !tracker.hasWindows(w.pid) else { return }
        perfLog.notice("quitting \(w.appName, privacy: .public): its last window was closed")
        app.terminate()
    }

    /// Pointer on a tile: refresh that window's picture once (it works for hidden and minimized
    /// windows too). Black frames are ignored and the old picture stays.
    private func hovered(_ id: UInt32) {
        for member in pairs.members(with: id) { Task { await thumbnails.refresh(member, ifOlderThan: 0.5) } }
    }

    func windowsChanged() {
        guard drag == nil else { changedDuringDrag = true; return }
        dissolveBrokenPairs()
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
                newWindowFocused(pick.windowID)
                return
            }
        }
        // An app opened around a click may lose the front again to the clicked window, which is
        // shown half a second later: it was opened last or is still opening, so it wins.
        if let opened = appeared.compactMap({ tracker.windows[$0] }).first(where: {
            $0.isVisible && graceLeft(for: $0.windowID) != nil && Self.justLaunched($0.pid)
        }) {
            perfLog.notice("new window \(opened.windowID) of a just opened app: taking over")
            activate(opened.windowID)
            return
        }
        // The user closed, minimized or hid the active window, or quit its app.
        if let id = activeID, tracker.windows[id]?.isVisible != true {
            let wait = 1.6 - Date().timeIntervalSince(shownAt)
            guard wait > 0 else { activeWindowGone(); return }
            // Just shown: its app may list no windows for a moment, or still say it is hidden.
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                if let self, running, activeID == id, tracker.windows[id]?.isVisible != true { windowsChanged() }
            }
        }
        relayout()
    }

    /// The most recently used window takes over, or (by default) no window is active until the user
    /// picks or opens one.
    private func activeWindowGone() {
        guard let id = activeID else { return }
        let gone = activeIDs, closed = tracker.windows[id] == nil
        let focused = tracker.focusedWindowID().flatMap { gone.contains($0) ? nil : tracker.windows[$0] }
        activeID = nil
        if store.settings.switchToRecentWindow {
            if let next = focused?.windowID {
                beginSwitch(to: next)
                showPartner(of: next)
                finishSwitch(to: next, outgoing: [], started: .now)
                return
            }
            if let next = tracker.windows.values.filter({ !gone.contains($0.windowID) }).max(by: { $0.lastActivated < $1.lastActivated }) {
                activate(next.windowID)
                return
            }
        } else if let focused, focused.isVisible, focused.pid == activePID {
            self.focused(focused.windowID)   // the app went on to another of its own windows
            return
        }
        // A click on the desktop brings it back, as after folding.
        foldedID = closed ? nil : id
        let front = NSWorkspace.shared.frontmostApplication
        perfLog.notice("the active window is gone (\(closed ? "closed" : "minimized or hidden", privacy: .public)): main area empty, \(front?.localizedName ?? "no app", privacy: .public) in front")
        // Its focus is left alone: the app stays in front, so ⌘N opens a new window. If it quit, macOS
        // hands the focus to some other app, which isn't the user's choice.
        if activePID.flatMap({ NSRunningApplication(processIdentifier: $0) })?.isTerminated ?? true {
            clicked = (0, .now)
            activateFinder()
        }
        relayout()
    }

    /// A pair whose window is gone (closed, its app quit) is no pair any more. Nor is the active one
    /// when the user minimized or hid one of its windows: the other fills the main area.
    private func dissolveBrokenPairs() {
        for pair in pairs.all {
            let missing = pair.members.filter { tracker.windows[$0] == nil }
            if let id = missing.first {
                let rest = missing.count == 1 ? pair.other(than: id) : nil
                let active = activeIDs.contains(id)
                pairs.remove(id)
                guard let rest else { continue }
                stripOrder = WindowSorting.replace(pair.left, with: rest, in: stripOrder)
                if active { stay(rest) }
                continue
            }
            guard activeIDs.contains(pair.left) else { continue }
            let away = pair.members.filter { tracker.windows[$0]?.isVisible != true }
            guard away.count == 1 else { continue }
            let wait = 1.6 - Date().timeIntervalSince(shownAt)
            if wait > 0 {   // just shown: the app may not have caught up yet
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    if let self, pairs.pair(of: pair.left) == pair { windowsChanged() }
                }
                continue
            }
            pairs.remove(away[0])
            stay(pair.other(than: away[0]))
        }
    }

    /// The window left over from the active pair has the main area to itself.
    private func stay(_ id: UInt32) {
        activeID = id
        soloFrames[id] = nil
        if let w = tracker.windows[id] {
            let full = LayoutEngine.windowFrame(content: layout.content, windowSize: w.knownFrame?.size ?? layout.content.size, resizable: w.isResizable)
            slider.stop(id)
            w.setFrame(full)
            tracker.setKnownFrame(id, full)
            clicked = (id, .now)
            w.bringBack()
        }
    }

    /// A window that turned out too wide for half the main area (some apps resize late) keeps
    /// the main area; the other one goes to the sidebar.
    private func splitFailed(_ id: UInt32, width: CGFloat) {
        guard let pair = pairs.pair(of: id), activeIDs.contains(id) else { return }
        perfLog.notice("\(id) needs \(width) pt: too wide for a pair")
        let other = pair.other(than: id)
        triedWidths[id] = (halfWidth, width)
        pairs.remove(id)
        stripOrder = WindowSorting.fold(other, in: stripOrder)
        stay(id)
        relayout()
    }

    // MARK: - Layout

    /// Full pass: place the active window, put every other visible window away, redraw the sidebar.
    ///
    /// Windows of the frontmost app are left alone when it isn't the active window's app: a new
    /// window (or OneStage's Settings) is listed by a rescan before its focus notification
    /// arrives, and putting it away then would hide the window the user just opened.
    func relayout() {
        guard running, drag == nil else { return }
        if settingsRelease != nil {
            layout = LayoutEngine.layout(screen: ScreenGeometry.usableArea, display: ScreenGeometry.displayArea, settings: store.settings)
            relayoutSidebar()
            return
        }
        placeActive()
        let activePIDs = activeIDs.compactMap { tracker.windows[$0]?.pid }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for w in tracker.windows.values where !activeIDs.contains(w.windowID) && w.isVisible {
            if let frontPID, w.pid == frontPID, !activePIDs.contains(frontPID) { continue }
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
        if running, activeIDs.contains(id) { refreshPictureSoon(id) }
        guard running, drag == nil, !slider.isMoving(id), activeIDs.contains(id) else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            // The user is dragging: drop any running checks and act once the mouse is released,
            // or, if the window moves without changing size, follow it (it may go to the sidebar).
            pendingChecks.removeValue(forKey: id)?.cancel()
            guard releaseWatch == nil else { return }
            let first = tracker.windows[id]?.liveFrame
            var resizing = false
            releaseWatch = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let held = NSEvent.pressedMouseButtons & 1 != 0
                    if held {
                        guard !resizing, let first, let now = self.tracker.windows[id]?.liveFrame else { return }
                        if now.size != first.size { resizing = true; return }
                        guard now.origin != first.origin else { return }
                    }
                    self.releaseWatch?.invalidate()
                    self.releaseWatch = nil
                    if held { self.beginWindowDrag(id) } else { self.reconcile(id, check: 0) }
                }
            }
            return
        }
        guard pendingChecks[id] == nil else { return }
        reconcile(id, check: 0)
    }

    /// Seconds before each re-check after a correction; after the last one the window is left be.
    private static let checkDelays: [Double] = [0.2, 0.3, 0.4, 0.5, 0.6]

    func reconcile(_ id: UInt32, check: Int) {
        pendingChecks.removeValue(forKey: id)?.cancel()
        guard running, drag == nil, activeIDs.contains(id), let w = tracker.windows[id], let live = w.liveFrame?.integral else { return }
        guard store.settings.keepMainWindowMaximised || pairs.pair(of: id) != nil else {
            tracker.setKnownFrame(id, live)
            return
        }
        let target = targetFrame(for: w)
        // Some windows settle a point off (Finder takes 1009 of 1010): close enough.
        if Self.nearlyEqual(live, target) { tracker.setKnownFrame(id, live); return }
        guard check < Self.checkDelays.count else {
            if pairs.pair(of: id) != nil, live.width > target.width + Self.widthSlack { splitFailed(id, width: live.width); return }
            perfLog.notice("the active window doesn't take the main area's frame; leaving it at \(String(describing: live), privacy: .public)")
            tracker.setKnownFrame(id, live)
            return
        }
        // Set before the frame: our own windows report the change synchronously.
        let item = DispatchWorkItem { [weak self] in self?.reconcile(id, check: check + 1) }
        pendingChecks[id] = item
        w.setFrame(target)
        tracker.setKnownFrame(id, target)
        perfLog.notice("put the active window back in the main area (check \(check), was \(String(describing: live), privacy: .public))")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.checkDelays[check], execute: item)
    }

    /// Where `w` goes in the content area: filling it, or (with "Keep maximised" off) its own
    /// frame moved or shrunk just enough to fit.
    ///
    /// A window of a pair fills its half whatever the setting.
    func targetFrame(for w: ManagedWindow) -> CGRect {
        let s = store.settings
        layout = LayoutEngine.layout(screen: ScreenGeometry.usableArea, display: ScreenGeometry.displayArea, settings: s)
        let slot = preview[w.windowID] ?? pairs.pair(of: w.windowID).map { .half($0.side(of: w.windowID)) }
        if let slot {
            let area = switch slot {
            case .half(let side): LayoutEngine.half(of: layout.content, side, gap: s.groupGap)
            }
            return LayoutEngine.windowFrame(content: area, windowSize: w.knownFrame?.size ?? area.size, resizable: w.isResizable)
        }
        if !s.keepMainWindowMaximised, let known = soloFrames[w.windowID] ?? w.knownFrame {
            return LayoutEngine.fit(known, into: layout.content, resizable: w.isResizable)
        }
        let size = w.knownFrame?.size ?? layout.content.size
        return LayoutEngine.windowFrame(content: layout.content, windowSize: size, resizable: w.isResizable)
    }

    /// Places the active window from its cached frame; no AX read on the hot path.
    func placeActive() {
        layout = LayoutEngine.layout(screen: ScreenGeometry.usableArea, display: ScreenGeometry.displayArea, settings: store.settings)
        for id in activeIDs {
            guard let w = tracker.windows[id] else { continue }
            let target = targetFrame(for: w)
            if pairs.pair(of: id) == nil { soloFrames[id] = nil }
            if w.knownFrame.map({ !Self.nearlyEqual($0.integral, target) }) ?? true {
                slider.stop(id)
                w.setFrame(target)
                tracker.setKnownFrame(id, target)
            }
        }
    }

    /// A new picture once an active window has kept its size and place for a moment.
    private func refreshPictureSoon(_ id: UInt32) {
        pictureRefresh[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pictureRefresh[id] = nil
            guard running, activeIDs.contains(id) else { return }
            if drag != nil { refreshPictureSoon(id) } else { Task { await thumbnails.refresh(id) } }
        }
        pictureRefresh[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// While a slider in Settings is dragged only the sidebar follows; the windows are placed at the
    /// release. Moving the Settings window under the pointer would change the slider's value again.
    func settingsChanged() {
        if running, settingsRelease == nil, NSEvent.pressedMouseButtons & 1 != 0 {
            // The button reads as released before the slider has handled its mouse-up, which would then
            // be measured in the moved window. So: default mode only (a slider tracks the mouse in
            // another one), and a step later.
            var released = false
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                    guard released else { released = true; return }
                    self.settingsRelease?.invalidate()
                    self.settingsRelease = nil
                    self.relayout()
                }
            }
            RunLoop.main.add(timer, forMode: .default)
            settingsRelease = timer
        }
        relayout()
    }

    func relayoutSidebar(springSpeed: Double? = nil) {
        let s = store.settings
        sidebar.setFrame(layout.sidebar, vertical: s.sidebarPosition.isVertical)
        // Like Stage Manager, the active window has no tile, unless the user wants one. A pair has one, its left window's.
        let active = activeIDs
        // A window being dragged out of the main area has its (empty) tile already.
        let draggedOut = drag.flatMap { !$0.fromTile && $0.place == .sidebar ? $0.id : nil }
        let listed = tracker.windows.values.filter { (showsActive || !active.contains($0.windowID) || $0.windowID == draggedOut) && pairs.tileID(of: $0.windowID) == $0.windowID }
        if s.ordering == .manual { updateManualOrder() }
        stripOrder = WindowSorting.tiles(stripOrder) { pairs.tileID(of: $0) }
        let ordered = WindowSorting.sorted(Array(listed), by: s.ordering, stripOrder: s.ordering == .manual ? manualOrder.ids : stripOrder)
        if s.ordering == .stageManager { stripOrder = ordered.map(\.windowID) }
        let models = ordered.map { w in
            let members = pairs.members(with: w.windowID).compactMap { tracker.windows[$0] }
            return TileModel(parts: members.map { .init(windowID: $0.windowID, icon: s.showAppIcons ? AppIcons.icon(for: $0.pid) : nil, badge: badge(of: $0)) },
                             title: members.count > 1 ? members.map(\.appName).joined(separator: " + ") : w.displayTitle,
                             isActive: active.contains(w.windowID) && w.windowID != draggedOut)
        }
        sidebar.animatesHover = self.springSpeed != nil
        let aspect = layout.content.height > 0 ? layout.content.width / layout.content.height : 1.6
        sidebar.update(models, padding: s.sidebarPadding, gap: s.tileGap, aspect: aspect, covered: layout.covered,
                       springSpeed: springSpeed) { [thumbnails] id in thumbnails.cache[id]?.layerContents }
    }

    /// New windows are taken in as the sidebar shows them now, so choosing "Manual" the first time
    /// changes nothing.
    private func updateManualOrder() {
        let shown = sidebar.orderedIDs.flatMap { pairs.members(with: $0) }
        let index = Dictionary(shown.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let windows = tracker.windows.values.sorted {
            let a = index[$0.windowID] ?? .max, b = index[$1.windowID] ?? .max
            return a != b ? a < b : $0.windowID < $1.windowID
        }
        manualOrder.update(windows.map { .init(id: $0.windowID, app: $0.bundleID ?? $0.appName) })
    }

    /// The Dock badge of the window's app: every window of an app shows it.
    private func badge(of w: ManagedWindow) -> String? {
        store.settings.showBadges ? w.bundleID.flatMap { dockBadges.badges[$0] } : nil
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
