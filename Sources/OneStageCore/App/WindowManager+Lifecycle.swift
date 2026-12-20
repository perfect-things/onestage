import AppKit

/// Windows coming and going: putting away, closing, the active window disappearing, broken pairs.
extension WindowManager {
    /// Hides the window's app, or puts the window away on its own when it shares the active
    /// window's app or is one of ours.
    func putAway(_ w: ManagedWindow) {
        guard !activeIDs.contains(w.windowID) else { return }
        slider.stop(w.windowID)
        if !canHideApp(of: w) {
            w.putAway()
            tracker.markPutAway(w.windowID)
            putAwayLedger.putAway(w.windowID)
        } else {
            NSRunningApplication(processIdentifier: w.pid)?.hide()
            tracker.markAppHidden(w.pid)
            putAwayLedger.hidApp(w.pid, bundleID: w.bundleID)
        }
    }

    /// Whether `w` can be put away by hiding its app; else it is put away on its own
    /// (`WindowRules.hidesApp` has the rules).
    func canHideApp(of w: ManagedWindow) -> Bool {
        WindowRules.hidesApp(
            sharesAppWithActive: activeIDs.contains { $0 != w.windowID && tracker.windows[$0]?.pid == w.pid },
            isOwn: w.isOwn, bundleID: w.bundleID,
            isRegularApp: NSRunningApplication(processIdentifier: w.pid)?.activationPolicy == .regular,
            showsPictureInPicture: { Self.showsPictureInPicture(w.pid) })
    }

    static func showsPictureInPicture(_ pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { w in
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid, let layer = w[kCGWindowLayer as String] as? Int,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return WindowFilter.isPictureInPicture(layer: layer, size: frame.size, alpha: w[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// Puts away visible windows of the active windows' apps that aren't active themselves.
    func putAwaySiblings() {
        let pids = Set(activeIDs.compactMap { tracker.windows[$0]?.pid })
        for w in tracker.windows.values where pids.contains(w.pid) && w.isVisible && !activeIDs.contains(w.windowID) {
            putAway(w)
            if thumbnails.cache[w.windowID] == nil { Task { await thumbnails.refresh(w.windowID) } }
        }
    }

    /// The close button on a tile. The window stays where it is, hidden or minimized, unless it has
    /// something to ask (unsaved changes): then it becomes the active one.
    func close(_ id: UInt32) {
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
    func quitIfWindowless(_ w: ManagedWindow) {
        guard !w.isOwn, w.bundleID != "com.apple.finder", let app = NSRunningApplication(processIdentifier: w.pid),
              app.activationPolicy == .regular, !Self.showsPictureInPicture(w.pid), !tracker.hasWindows(w.pid) else { return }
        perfLog.notice("quitting \(w.appName, privacy: .public): its last window was closed")
        app.terminate()
    }

    /// Pointer on a tile: refresh that window's picture once (it works for hidden and minimized
    /// windows too). Black frames are ignored and the old picture stays.
    func hovered(_ id: UInt32) {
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
            let wait = Timings.justShown - Date().timeIntervalSince(shownAt)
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
    func activeWindowGone() {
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
    func dissolveBrokenPairs() {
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
            let wait = Timings.justShown - Date().timeIntervalSince(shownAt)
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
    func stay(_ id: UInt32) {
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
    func splitFailed(_ id: UInt32, width: CGFloat) {
        guard let pair = pairs.pair(of: id), activeIDs.contains(id) else { return }
        perfLog.notice("\(id) needs \(width) pt: too wide for a pair")
        let other = pair.other(than: id)
        triedWidths[id] = (halfWidth, width)
        pairs.remove(id)
        stripOrder = WindowSorting.fold(other, in: stripOrder)
        stay(id)
        relayout()
    }
}
