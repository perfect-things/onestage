import AppKit

/// Owns the layout: puts the active window in the content area, keeps the inactive ones stacked
/// behind it (they may go stale — accepted), and drives the sidebar and the backdrop.
///
/// Stacking, top to bottom: sidebar panel (floating level) › active window › backdrop panel
/// (only for fixed-size active windows) › inactive managed windows, all sized to the content area
/// so none peeks out into the gap, the sidebar or the margins.
@MainActor
final class WindowManager {
    private let store: SettingsStore
    private let tracker = WindowTracker()
    private let thumbnails = ThumbnailService()
    private let sidebar = SidebarPanel()
    private let backdrop = BackdropPanel()
    private var activeID: UInt32?
    private var layout = Layout(sidebar: nil, content: .zero)
    private var running = false
    private var pendingActiveSnapshot: DispatchWorkItem?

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
        activeID = tracker.focusedWindowID() ?? tracker.windows.keys.first
        if let id = activeID { tracker.noteActivated(id) }
        relayout()
        // Seed thumbnails: every window currently on screen can be captured now.
        Task { for id in tracker.windows.keys { await thumbnails.snapshot(id) } }
    }

    func stop() {
        running = false
        sidebar.setFrame(nil, vertical: true)
        backdrop.hide()
        Task { await thumbnails.setLive([], fps: nil) }
    }

    var isRunning: Bool { running }

    // MARK: - Events

    /// Sidebar click: snapshot the outgoing window while it is still visible, then swap.
    private func activate(_ id: UInt32) {
        guard let w = tracker.windows[id], id != activeID else { return }
        let outgoing = activeID
        Task {
            if let outgoing { await thumbnails.snapshot(outgoing) }
            NSRunningApplication(processIdentifier: w.pid)?.activate()
            becomeActive(id)
            // TODO: slide animation (outgoing thumbnail → its tile, incoming tile → content area),
            // duration = store.settings.animationSpeed.duration.
        }
    }

    /// Focus changed by any means (⌘Tab, Dock, an app raising itself, our own activate).
    private func focused(_ id: UInt32) {
        guard running, id != activeID else { return }
        becomeActive(id)
    }

    private func becomeActive(_ id: UInt32) {
        activeID = id
        tracker.noteActivated(id)
        relayout()
        // The window we just left was probably already covered (external switch), so refresh the
        // cache of the new active window shortly after it settles: the cache is then never older
        // than the window's last activation.
        pendingActiveSnapshot?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in await self?.thumbnails.snapshot(id) }
        }
        pendingActiveSnapshot = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func hovered(_ id: UInt32) {
        guard store.settings.thumbnailMode == .hoverRefresh else { return }
        Task { await thumbnails.snapshot(id) }   // black frames are ignored, the old still stays
    }

    private func windowsChanged() {
        if let id = activeID, tracker.windows[id] == nil { activeID = tracker.focusedWindowID() ?? tracker.windows.keys.first }
        relayout()
    }

    // MARK: - Layout

    func relayout() {
        guard running else { return }
        let s = store.settings
        layout = LayoutEngine.layout(screen: ScreenGeometry.usableArea, settings: s)

        // Place every managed window in the content area; the active one goes on top.
        var activeFrame: CGRect?
        for w in tracker.windows.values {
            let size = AX.size(w.element) ?? layout.content.size
            let target = LayoutEngine.windowFrame(content: layout.content, padding: s.windowPadding, windowSize: size, resizable: w.isResizable)
            if AX.frame(w.element)?.integral != target { AX.setFrame(w.element, target, resize: w.isResizable) }
            if w.windowID == activeID { activeFrame = target }
        }
        if let id = activeID, let w = tracker.windows[id] {
            AX.raise(w.element)
            // A resizable active window covers every inactive one (they share its padded frame or are
            // centred inside it); a fixed-size one doesn't, so hide the rest behind the backdrop.
            if !w.isResizable, activeFrame != nil {
                backdrop.show(frame: layout.content, below: id)
            } else {
                backdrop.hide()
            }
        } else {
            backdrop.hide()
        }

        sidebar.setFrame(layout.sidebar, vertical: s.sidebarPosition.isVertical)
        let ordered = WindowSorting.sorted(Array(tracker.windows.values), by: s.ordering, manualOrder: s.manualOrder)
        let models = ordered.map { w in
            TileModel(windowID: w.windowID, title: w.displayTitle,
                      icon: s.showAppIcons ? NSRunningApplication(processIdentifier: w.pid)?.icon : nil,
                      isActive: w.windowID == activeID)
        }
        let aspect = layout.content.height > 0 ? layout.content.width / layout.content.height : 1.6
        sidebar.update(models, spacing: s.tileSpacing, aspect: aspect) { [thumbnails] id in thumbnails.cache[id]?.layerContents }
        // TODO: notification badges (reuse Wicher's DockBadges) when s.showBadges.
    }

    private func updateLiveCapture() {
        let fps = store.settings.thumbnailMode.liveFPS
        var visible = sidebar.visibleWindowIDs
        if let a = activeID { visible.remove(a) }   // the active window is on screen anyway
        Task { await thumbnails.setLive(visible, fps: fps) }
    }
}
