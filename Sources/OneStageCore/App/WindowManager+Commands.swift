import AppKit

/// Runs the commands of `CommandRegistry`. Each goes through the same code as the gesture it stands
/// for (a click, a drop, the split or close button), and says why when it can't run, where a
/// gesture would just do nothing.
extension WindowManager {
    func perform(_ request: CommandRequest) async -> Result<CommandOutput, CommandError> {
        let command: ParsedCommand
        switch ParsedCommand.parse(request) {
        case .success(let c): command = c
        case .failure(let e): return .failure(e)
        }
        if command.spec.name == "palette" {   // its shortcut pressed again closes it
            if palette.isOpen { palette.close() } else { palette.show() }
            return .success(.done)
        }
        if let run = appCommands[command.spec.name] {
            run()
            return .success(.done)
        }
        guard running else { return .failure(CommandError("OneStage is paused.")) }
        guard drag == nil else { return .failure(CommandError("A window is being dragged.")) }
        landPendingSwitch()
        for id in command.windows where tracker.windows[id] == nil {
            return .failure(CommandError("No window \(id). `list` shows the IDs."))
        }
        if !placesWindows, ["fullSize", "zoomIn", "zoomOut", "moveLeft", "moveRight"].contains(command.spec.name) {
            return .failure(CommandError("\(command.spec.title) needs Keep maximised on: with it off, OneStage doesn't move or resize windows."))
        }
        let target = command.windows.first ?? activeID
        switch command.spec.name {
        case "list":
            return .success(.entries(entries()))
        case "find":
            guard let match = WindowSearch.best(command.text ?? "", in: entries()) else {
                return .failure(CommandError("No window matches \"\(command.text ?? "")\"."))
            }
            return .success(.entry(match))
        case "activate":
            guard let id = target else { return .failure(CommandError("Which window?")) }
            activate(id)
        case "group":
            return group(command.windows[0], command.windows[1])
        case "ungroup":
            guard let id = target, pairs.pair(of: id) != nil else { return .failure(CommandError("Not a group.")) }
            split(id)
        case "close":
            guard let id = target else { return .failure(CommandError("No window is active.")) }
            switch await closeWindow(id) {
            case .noCloseButton?: return .failure(CommandError("The window has no close button."))
            case nil: return .failure(CommandError("Nothing to close."))
            default: break
            }
        case "reorder":
            return moveTile(of: command.windows[0], to: command.index ?? 0)
        case "fullSize":
            guard let id = activeID, pairs.pair(of: id) != nil else { return .failure(CommandError("Full size is for a window of a group.")) }
            toggleFullSize()
        case "zoomIn", "zoomOut":
            return zoom(command.windows.first, in: command.spec.name == "zoomIn")
        case "focusNext", "focusPrevious":
            guard let next = SidebarWalk.neighbor(tiles: sidebar.orderedIDs, active: activeID.map(pairs.tileID),
                                                  cursor: cursorForWalk(), forward: command.spec.name == "focusNext")
            else { return .failure(CommandError("There is no other window.")) }
            activate(next)
        case "focusLeft", "focusRight":
            return focusSide(command.spec.name == "focusLeft" ? .left : .right)
        case "moveUp", "moveDown":
            guard let id = activeID else { return .failure(CommandError("No window is active.")) }
            let tiles = virtualTiles(), tile = pairs.tileID(of: id)
            guard let i = tiles.firstIndex(of: tile) else { return .failure(CommandError("No window is active.")) }
            let to = i + (command.spec.name == "moveUp" ? -1 : 1)
            guard tiles.indices.contains(to) else { return .failure(CommandError("Already at the \(to < 0 ? "top" : "bottom").")) }
            return moveTile(of: id, to: to)
        case "moveLeft", "moveRight":
            return moveSide(command.spec.name == "moveLeft" ? .left : .right)
        default:
            return .failure(CommandError("\(command.spec.name) isn't available yet."))
        }
        return .success(.done)
    }

    // MARK: - Reading

    /// The tiles in the sidebar's order, with the active window or group where it counts as being
    /// when it has no tile of its own.
    func virtualTiles() -> [UInt32] {
        var tiles = sidebar.orderedIDs
        if let active = activeID.map(pairs.tileID), !tiles.contains(active) {
            tiles.insert(active, at: min(max(cursorForWalk() ?? 0, 0), tiles.count))
        }
        return tiles
    }

    /// The Manual order has a place for the active window: the tiles above it. The other orders
    /// keep the cursor the last switch left.
    private func cursorForWalk() -> Int? {
        guard isManual, let active = activeID else { return walkCursor }
        var seen = Set<UInt32>(), above = 0
        for id in manualOrder.ids {
            let tile = pairs.tileID(of: id)
            if tile == pairs.tileID(of: active) { return above }
            if seen.insert(tile).inserted, sidebar.orderedIDs.contains(tile) { above += 1 }
        }
        return walkCursor
    }

    func entries() -> [WindowEntry] {
        let shown = sidebar.orderedIDs, active = Set(activeIDs)
        return virtualTiles().compactMap { tile in
            let members = pairs.members(with: tile).compactMap { tracker.windows[$0] }
            guard let first = members.first else { return nil }
            let group = members.count > 1
            return WindowEntry(id: first.windowID, isGroup: group, children: group ? members.map(\.windowID) : [],
                               title: group ? members.map(\.appName).joined(separator: " + ") : first.displayTitle,
                               app: group ? nil : first.appName, bundleID: group ? nil : first.bundleID,
                               active: members.contains { active.contains($0.windowID) },
                               position: shown.firstIndex(of: tile))
        }
    }

    // MARK: - Acting

    /// Two single windows side by side, `a` on the left: in the sidebar, or in the main area if one of
    /// them is active. The same path as dropping one tile on the other.
    private func group(_ a: UInt32, _ b: UInt32) -> Result<CommandOutput, CommandError> {
        guard a != b else { return .failure(CommandError("A window can't be grouped with itself.")) }
        guard mayGroup(a, b) else { return .failure(CommandError("Both windows must be on their own, and narrow enough for half the main area.")) }
        if let active = activeID, [a, b].contains(active), ![a, b].allSatisfy(takesHalf) {
            return .failure(CommandError("A window is too wide for half the main area."))
        }
        let image = picture(a)
        let from = sidebar.tileFrame(a, fitting: image.map { CGSize(width: $0.width, height: $0.height) })
            ?? tracker.windows[a]?.knownFrame ?? layout.content
        dropOnTile(Drag(id: a, fromTile: true, image: image, size: from.size, place: .sidebar), b, .left, from: from)
        return .success(.done)
    }

    /// Moves a window's tile to place `index`, switching to the Manual order first (the user's call),
    /// keeping the order as it is shown.
    private func moveTile(of id: UInt32, to index: Int) -> Result<CommandOutput, CommandError> {
        var tiles = virtualTiles()
        let tile = pairs.tileID(of: id)
        guard let from = tiles.firstIndex(of: tile) else { return .failure(CommandError("That window has no place in the sidebar.")) }
        tiles.remove(at: from)
        tiles.insert(tile, at: min(index, tiles.count))
        if !isManual {
            updateManualOrder()
            store.settings.ordering = .manual
        }
        manualOrder.arrange(tiles.flatMap { pairs.members(with: $0) })
        relayoutSidebar(springSpeed: springSpeed)
        return .success(.done)
    }

    /// Full size on (or off) for a window of a group, switching to its group first.
    private func zoom(_ id: UInt32?, in zoomIn: Bool) -> Result<CommandOutput, CommandError> {
        guard let id = id ?? activeID else { return .failure(CommandError("No window is active.")) }
        guard pairs.pair(of: id) != nil else { return .failure(CommandError("Full size is for a window of a group.")) }
        if !zoomIn {
            guard fullSizeID != nil, activeIDs.contains(id) else { return .success(.done) }
            toggleFullSize()
            return .success(.done)
        }
        if !activeIDs.contains(id) {
            activate(id)
            landPendingSwitch()
        }
        if activeID != id { _ = focusWindow(id) }
        if fullSizeID != id { toggleFullSize() }
        return .success(.done)
    }

    private func focusSide(_ side: Side) -> Result<CommandOutput, CommandError> {
        guard let id = activeID, let pair = pairs.pair(of: id) else { return .failure(CommandError("No group is active.")) }
        return focusWindow(pair.window(at: side))
    }

    /// Moves the focus to the other window of the active group, as a click on it would.
    private func focusWindow(_ id: UInt32) -> Result<CommandOutput, CommandError> {
        guard activeIDs.contains(id), let w = tracker.windows[id] else { return .failure(CommandError("Not in the main area.")) }
        guard id != activeID else { return .success(.done) }
        let wasFullSize = fullSizeID != nil
        clicked = (id, .now)   // its app's focus reports are ours, not the user's
        activeID = id
        tracker.noteActivated(id)
        w.bringBack()   // activates its app too: the two windows are often from different apps
        if wasFullSize && fullSizeID == nil { placeActive() }
        return .success(.done)
    }

    /// Puts the focused window of the active group on `side`; the other one slides over.
    private func moveSide(_ side: Side) -> Result<CommandOutput, CommandError> {
        guard let id = activeID, let pair = pairs.pair(of: id) else { return .failure(CommandError("No group is active.")) }
        guard pair.side(of: id) != side else { return .success(.done) }
        let other = pair.other(than: id)
        pairs.join(id, at: side, with: other)
        if isManual { manualOrder.swap(id, other) }   // a pair's windows stay neighbours, left first
        clicked = (id, .now)
        for member in [other, id] { arrange(member) }
        relayoutSidebar(springSpeed: springSpeed)   // its tile, if shown, swaps its pictures too
        return .success(.done)
    }
}
