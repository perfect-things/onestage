import AppKit

/// Placing the active windows in the main area and keeping them there.
extension WindowManager {
    // MARK: - Layout

    /// Full pass: place the active window, put every other visible window away, redraw the sidebar.
    ///
    /// Windows of the frontmost app are left alone when it isn't the active window's app: a new
    /// window (or OneStage's Settings) is listed by a rescan before its focus notification
    /// arrives, and putting it away then would hide the window the user just opened.
    func relayout() {
        guard running, drag == nil else { return }
        if settingsRelease != nil {
            updateLayout()
            relayoutSidebar()
            return
        }
        placeActive()
        let listed = tracker.windows.values.map { WindowRules.Listed(id: $0.windowID, pid: $0.pid, isVisible: $0.isVisible) }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for id in WindowRules.toPutAway(listed, active: activeIDs, frontPID: frontPID) {
            if let w = tracker.windows[id] { putAway(w) }
        }
        relayoutSidebar()
    }

    // MARK: - Keeping the sidebar's space free

    /// The active window was moved or resized (a drag, a resize, zoom, macOS tiling, the app).
    /// macOS can't reserve screen space, so the window goes back to the main area ("Keep
    /// maximised"), or, with it off, stays there and its frame is remembered.
    ///
    /// The correction is immediate once the mouse is up. Some apps (Electron: VS Code, Fastmail)
    /// apply a resize asynchronously and can undo it, so it is then checked at growing intervals
    /// (`checkDelays`) and redone until the frame holds. Notifications during that run (our own
    /// echoes, the app's late resizes) are left to the checks.
    func geometryChanged(_ id: UInt32) {
        // A full-size window's picture would have the wrong shape for its half of the tile.
        if running, activeIDs.contains(id), id != fullSizeID { refreshPictureSoon(id) }
        guard running, drag == nil, !slider.isMoving(id), activeIDs.contains(id) else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            // The user is dragging: drop any running checks and act once the mouse is released,
            // or, if the window moves without changing size, follow it (it may go to the sidebar).
            pendingChecks.removeValue(forKey: id)?.cancel()
            pendingOrigins[id] = nil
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
    private static var checkDelays: [TimeInterval] { Timings.frameChecks }

    func reconcile(_ id: UInt32, check: Int) {
        pendingChecks.removeValue(forKey: id)?.cancel()
        guard running, drag == nil, activeIDs.contains(id), let w = tracker.windows[id], let live = w.liveFrame?.integral else { return }
        guard placesWindows else {
            // Left where it is, unless it is still on its way to where it was dropped.
            guard let origin = pendingOrigins[id], !Self.isAt(origin, live), check < Self.checkDelays.count else {
                pendingOrigins[id] = nil
                tracker.setKnownFrame(id, live)
                return
            }
            let item = DispatchWorkItem { [weak self] in self?.reconcile(id, check: check + 1) }
            pendingChecks[id] = item
            w.setOrigin(origin)
            tracker.setKnownFrame(id, CGRect(origin: origin, size: live.size))
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.checkDelays[check], execute: item)
            return
        }
        updateLayout()   // the Dock or the menu bar may have changed size since
        let target = targetFrame(for: w)
        switch WindowRules.frameVerdict(live: live, target: target, check: check, delays: Self.checkDelays,
                                        inPair: pairs.pair(of: id) != nil, widthSlack: Self.widthSlack) {
        case .settled:
            tracker.setKnownFrame(id, live)
        case .tooWideForPair(let width):
            splitFailed(id, width: width)
        case .giveUp:
            perfLog.notice("the active window doesn't take the main area's frame; leaving it at \(String(describing: live), privacy: .public)")
            tracker.setKnownFrame(id, live)
        case .correct(let delay):
            // Set before the frame: our own windows report the change synchronously.
            let item = DispatchWorkItem { [weak self] in self?.reconcile(id, check: check + 1) }
            pendingChecks[id] = item
            w.setFrame(target)
            tracker.setKnownFrame(id, target)
            perfLog.notice("put the active window back in the main area (check \(check), was \(String(describing: live), privacy: .public))")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    /// Exact to the point: `straighten` moves a window by one on purpose.
    static func isAt(_ origin: CGPoint, _ frame: CGRect) -> Bool {
        abs(frame.minX - origin.x) < 0.5 && abs(frame.minY - origin.y) < 0.5
    }

    /// The sidebar and the main area for the screen and settings as they are now.
    func updateLayout() {
        layout = LayoutEngine.layout(screen: ScreenGeometry.usableArea, display: ScreenGeometry.displayArea, settings: store.settings)
    }

    /// Where `w` goes: filling the content area, or its half of it in a pair. With "Keep maximised"
    /// off, where it is already (or was just dropped). Reads `layout`, as `placeActive`
    /// (every switch and relayout) or `reconcile` last computed it.
    func targetFrame(for w: ManagedWindow) -> CGRect {
        guard placesWindows else {
            let own = w.knownFrame ?? w.liveFrame ?? layout.content
            return CGRect(origin: pendingOrigins[w.windowID] ?? own.origin, size: own.size)
        }
        if w.windowID == fullSizeID, drag == nil, preview.isEmpty, pairs.pair(of: w.windowID) != nil {
            return LayoutEngine.windowFrame(content: layout.content, windowSize: w.knownFrame?.size ?? layout.content.size, resizable: w.isResizable)
        }
        let slot = preview[w.windowID] ?? pairs.pair(of: w.windowID).map { .half($0.side(of: w.windowID)) }
        if let slot {
            let area = switch slot {
            case .half(let side): LayoutEngine.half(of: layout.content, side, gap: store.settings.groupGap)
            }
            return LayoutEngine.windowFrame(content: area, windowSize: w.knownFrame?.size ?? area.size, resizable: w.isResizable)
        }
        let size = w.knownFrame?.size ?? layout.content.size
        return LayoutEngine.windowFrame(content: layout.content, windowSize: size, resizable: w.isResizable)
    }

    /// Places the active window from its cached frame; no AX read on the hot path.
    func placeActive() {
        updateLayout()
        guard placesWindows else {
            fullSizeID = nil
            for id in activeIDs { if let origin = pendingOrigins[id] { tracker.windows[id]?.setOrigin(origin) } }
            return
        }
        pendingOrigins = [:]
        for id in activeIDs {
            guard let w = tracker.windows[id] else { continue }
            let target = targetFrame(for: w)
            if w.knownFrame.map({ !Self.nearlyEqual($0.integral, target) }) ?? true {
                slider.stop(id)
                w.setFrame(target)
                tracker.setKnownFrame(id, target)
            }
        }
    }

    /// A new picture once an active window has kept its size and place for a moment.
    func refreshPictureSoon(_ id: UInt32) {
        pictureRefresh[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pictureRefresh[id] = nil
            guard running, activeIDs.contains(id) else { return }
            if drag != nil { refreshPictureSoon(id) } else { Task { await thumbnails.refresh(id) } }
        }
        pictureRefresh[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Timings.settledPicture, execute: work)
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

    /// Gives the focused window of the active group the whole main area, over its partner, or puts
    /// it back beside it (the full-size shortcut). Switching away also puts it back.
    func toggleFullSize() {
        guard running, placesWindows, drag == nil, let id = activeID, pairs.pair(of: id) != nil, tracker.windows[id] != nil else {
            NSSound.beep()
            return
        }
        fullSizeID = fullSizeID == id ? nil : id
        perfLog.notice("full size \(self.fullSizeID == nil ? "off" : "on", privacy: .public) for \(id)")
        tracker.windows[id]?.bringBack()   // on top of its partner, whose app may be the frontmost one
        placeActive()
        // Electron apps apply a resize late: check, as after any correction.
        DispatchQueue.main.asyncAfter(deadline: .now() + Timings.frameChecks[0]) { [weak self] in
            guard let self else { return }
            for member in activeIDs where pendingChecks[member] == nil { reconcile(member, check: 0) }
        }
        if fullSizeID == nil { Task { await thumbnails.refresh(id) } }   // its half-size picture again
    }
}
