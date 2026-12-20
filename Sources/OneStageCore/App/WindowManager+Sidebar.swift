import AppKit

/// The sidebar's tiles, their order and badges.
extension WindowManager {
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
    func updateManualOrder() {
        let shown = sidebar.orderedIDs.flatMap { pairs.members(with: $0) }
        let index = Dictionary(shown.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let windows = tracker.windows.values.sorted {
            let a = index[$0.windowID] ?? .max, b = index[$1.windowID] ?? .max
            return a != b ? a < b : $0.windowID < $1.windowID
        }
        manualOrder.update(windows.map { .init(id: $0.windowID, app: $0.bundleID ?? $0.appName) })
    }

    /// The Dock badge of the window's app: every window of an app shows it.
    func badge(of w: ManagedWindow) -> String? {
        store.settings.showBadges ? w.bundleID.flatMap { dockBadges.badges[$0] } : nil
    }
}
