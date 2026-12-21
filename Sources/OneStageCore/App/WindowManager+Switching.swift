import AppKit

/// Switching: sidebar clicks, focus changes, folding, and the animation that goes with them.
extension WindowManager {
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
    func bringBack(_ ids: [UInt32], focusing id: UInt32) {
        for other in ids where other != id { tracker.windows[other]?.show() }
        tracker.windows[id]?.bringBack()
        keepFocus(on: id)
    }

    /// Un-minimizing the other window of a pair from the **same app** takes the focus a moment
    /// later (measured 4 of 4 times): give it back.
    func keepFocus(on id: UInt32) {
        guard let pair = pairs.pair(of: id), let pid = tracker.windows[id]?.pid,
              tracker.windows[pair.other(than: id)]?.pid == pid else { return }
        for delay in Timings.partnerFocus {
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
    func focused(_ id: UInt32) {
        guard running, drag == nil, id != activeID else { return }
        // During an animated switch the outgoing app is hidden before the target is shown, so
        // macOS briefly focuses something else (often Finder): ignore it until the switch lands.
        if let left = graceLeft(for: id) {
            perfLog.notice("ignored stale focus report right after a click")
            recheckFocus(after: left)
            return
        }
        // The other window of the active pair: only the focus moves.
        if activeIDs.contains(id) {
            let wasFullSize = fullSizeID != nil
            activeID = id
            tracker.noteActivated(id)
            if wasFullSize && fullSizeID == nil { placeActive() }   // the partner took the focus: back side by side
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

    /// A report ignored during the grace can have been the user's: ⌘Tab into a pair and straight out
    /// again lands within it, and nothing reports that focus again. Once the grace is over, whatever
    /// really has the focus counts.
    func recheckFocus(after delay: Duration) {
        focusRecheck?.cancel()
        focusRecheck = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, running, drag == nil, activeID != nil,
                  // A slow click whose app never came to the front: the old app's focus isn't the user's choice.
                  let click = clicked?.at, landedClick == click,
                  let id = tracker.focusedWindowID(), !activeIDs.contains(id) else { return }
            perfLog.notice("focus moved on during the grace: \(id)")
            focused(id)   // still in a (newer) grace: it waits for that one
        }
    }

    static func justLaunched(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.launchDate.map { $0.timeIntervalSinceNow > -Timings.justLaunched } ?? false
    }

    /// How much longer focus reports for `id` count as leftovers of the last click; nil if they don't.
    func graceLeft(for id: UInt32) -> Duration? {
        guard let c = clicked, c.id != id else { return nil }
        let left = Timings.clickGrace + .seconds(store.settings.animationSpeed.duration) - (ContinuousClock.now - c.at)
        return left > .zero ? left : nil
    }

    /// A new window of the frontmost app becomes the active one, also right after a click, when
    /// focus reports are ignored: it is only reported once, so ignoring it would leave it
    /// unmanaged on screen.
    func newWindowFocused(_ id: UInt32) {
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
    func showPartner(of id: UInt32) {
        guard let pair = pairs.pair(of: id) else { return }
        // Its focus reports must not count as the user's choice.
        clicked = (id, .now)
        tracker.windows[pair.other(than: id)]?.show()
        keepFocus(on: id)
    }

    /// The model and the sidebar: `id` (with its pair) becomes active. No window is touched.
    func beginSwitch(to id: UInt32, springSpeed: Double? = nil) {
        walkCursor = SidebarWalk.cursor(afterSwitchTo: sidebar.orderedIDs.firstIndex(of: pairs.tileID(of: id)), ordering: store.settings.ordering)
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
            putAwayLedger.shown(member, pid: tracker.windows[member]?.pid)
            tracker.noteActivated(member)
        }
    }

    /// The windows: place the new active one; put the outgoing one away once the new app is
    /// frontmost; refresh pictures that are stale. Nothing here blocks the click.
    func finishSwitch(to id: UInt32, outgoing: [UInt32], started: ContinuousClock.Instant) {
        placeActive()
        let targetPID = tracker.windows[id]?.pid
        let click = clicked?.at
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
            if let targetPID, await waitUntilFrontmost(targetPID) { landedClick = click }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + Timings.settledPicture, execute: work)
    }

    /// The best picture of a window for the animation: the large one, else the thumbnail.
    func picture(_ id: UInt32) -> CGImage? {
        if let big = thumbnails.largePicture(id) { return big }
        if case .image(let i)? = thumbnails.cache[id] { return i }
        return nil
    }

    /// - Returns: whether it did in time.
    @discardableResult
    func waitUntilFrontmost(_ pid: pid_t) async -> Bool {
        let deadline = ContinuousClock.now + Timings.frontmostWait
        while ContinuousClock.now < deadline {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        perfLog.notice("app \(pid) never became frontmost")
        return false
    }

    static func isOnScreen(_ id: UInt32) -> Bool {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]])?.first
        else { return false }
        return (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
    }
}
