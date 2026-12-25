import AppKit

/// Dragging windows between the sidebar and the main area, to make pairs and break them up.
///
/// Two drags, one mechanism: a dragged tile (`beginTileDrag`), and an active window dragged
/// by its title bar (`beginWindowDrag`). Either way a timer polls the pointer and the button until
/// the release, so a missed event can't leave a drag hanging. While one runs (`drag` != nil)
/// focus reports, rescans and frame corrections are ignored, and caught up with at the end.
///
/// The active windows make room at once: they are the real windows, resized once and slid with AX.
///
/// With "Keep maximised" off (`placesWindows`) nothing makes room: a dropped tile's window opens where
/// it was dropped, at its own size, and the others stay where they are.
extension WindowManager {
    enum PreviewSlot { case half(Side) }

    struct Drag {
        enum Place: Equatable { case sidebar, half(Side) }
        let id: UInt32
        /// From a tile; else an active window dragged by its title bar.
        let fromTile: Bool
        let image: CGImage?
        /// The size of the picture under the pointer.
        let size: CGSize
        /// The window is narrow enough for half the main area. Checked when a tile first leaves the
        /// sidebar: checking resizes the window, which would slow down a click that slipped into a drag.
        var fits = true
        var place: Place
        /// A tile that has been outside the sidebar. One that hasn't may be a click that slipped.
        var leftSidebar = false
        /// The manual order before the drag, once the tile has been moved in the sidebar.
        var orderBefore: ManualOrder?
        /// The tile under the pointer, since when, and the half of it the pointer is in. It becomes
        /// `group` after a moment, so tiles passed on the way don't light up, nor does a click
        /// that slipped onto the next tile make a group.
        var over: (id: UInt32, since: ContinuousClock.Instant)?
        /// Released now, the dragged window forms a group with this one, on this side of it.
        var group: (id: UInt32, side: Side)?
        /// The picture's size under the pointer; smaller over a tile to group with, to show it.
        var scale: CGFloat = 1
        /// The active window is too wide for half: nothing can be dropped beside it.
        var refused = false
        /// The other window of the pair a dragged real window was in.
        var partner: UInt32?
        /// With "Keep maximised" off: where the dragged real window was before the drag.
        var startFrame: CGRect?
        /// The outline of where a dragged tile's window would open, as last drawn.
        var landing: CGRect?
        /// A dragged real window that is hidden while its picture is over the sidebar.
        var hidden = false
        var timer: Timer?
        var escape: Any?
    }

    /// How much wider than asked a window may end up (terminals snap to whole characters).
    static let widthSlack: CGFloat = 12
    /// How far past the middle the pointer goes before the sides swap.
    private static let swapSlack: CGFloat = 24
    /// How long the pointer rests on a tile before it offers to form a group.
    private static let groupDelay: Duration = .milliseconds(150)

    var halfWidth: CGFloat { LayoutEngine.half(of: layout.content, .left, gap: store.settings.groupGap).width }

    private static var pointer: CGPoint { ScreenGeometry.toAX(CGRect(origin: NSEvent.mouseLocation, size: .zero)).origin }

    private func place(at p: CGPoint, before: Drag.Place) -> Drag.Place {
        if layout.sidebar?.contains(p) == true { return .sidebar }
        let shift: CGFloat = switch before {
        case .half(.left): Self.swapSlack
        case .half(.right): -Self.swapSlack
        case .sidebar: 0
        }
        return .half(p.x < layout.content.midX + shift ? .left : .right)
    }

    private func pictureFrame(at p: CGPoint, _ size: CGSize) -> CGRect {
        CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height)
    }

    /// Whether the window can be as narrow as half the main area: asked by trying, once per width.
    func takesHalf(_ id: UInt32) -> Bool {
        guard let w = tracker.windows[id] else { return false }
        guard placesWindows else { return true }   // it keeps its width
        let half = halfWidth
        if let t = triedWidths[id], abs(t.asked - half) < 1 { return t.got <= half + Self.widthSlack }
        let before = w.liveFrame
        let got = w.tryWidth(half)
        triedWidths[id] = (half, got)
        let fits = got <= half + Self.widthSlack
        // An inactive window, or one that won't be split, gets its size back.
        if let before, !fits || !activeIDs.contains(id) { w.setFrame(before) }
        perfLog.notice("\(id) (\(w.appName, privacy: .public)) asked for \(half) pt, took \(got): \(fits ? "fits" : "too wide", privacy: .public)")
        return fits
    }

    // MARK: - Start

    /// A tile was pressed and moved.
    func beginTileDrag(_ id: UInt32) {
        guard running, drag == nil, tracker.windows[id] != nil else { return }
        landPendingSwitch()
        let isPair = pairs.pair(of: id) != nil
        let image = isPair ? pairPicture(id) : picture(id)
        let size = isPair ? sidebar.pictureSize
            : sidebar.tileFrame(id, fitting: image.map { CGSize(width: $0.width, height: $0.height) }, asShown: true)?.size ?? sidebar.pictureSize
        start(Drag(id: id, fromTile: true, image: image, size: size, place: .sidebar))
        for member in pairs.members(with: id) { sidebar.setTileHidden(member, true) }
        dragOverlay.showPicture(image, at: pictureFrame(at: Self.pointer, size))
        drag?.escape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let isEscape = e.keyCode == 53
            MainActor.assumeIsolated { if isEscape { self?.cancelDrag() } }
        }
    }

    /// A pair's two pictures side by side, as its tile shows them.
    private func pairPicture(_ id: UInt32) -> CGImage? {
        let scale: CGFloat = 2, size = sidebar.pictureSize
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        for (member, side) in zip(pairs.members(with: id), [Side.left, .right]) {
            guard let image = picture(member) else { continue }
            let half = LayoutEngine.half(of: CGRect(origin: .zero, size: size), side, gap: SidebarPanel.pairGap)
            context.draw(image, in: LayoutEngine.aspectFit(CGSize(width: image.width, height: image.height), in: half))
        }
        return context.makeImage()
    }

    /// An active window is being dragged by its title bar.
    func beginWindowDrag(_ id: UInt32) {
        guard running, drag == nil, activeIDs.contains(id) else { return }
        landPendingSwitch()
        let image = picture(id)
        let size = image.map { LayoutEngine.aspectFit(CGSize(width: $0.width, height: $0.height), in: CGRect(origin: .zero, size: sidebar.pictureSize)).size }
            ?? sidebar.pictureSize
        let pair = pairs.pair(of: id), side = pair?.side(of: id)
        start(Drag(id: id, fromTile: false, image: image, size: size, place: .half(side ?? .left), partner: pair?.other(than: id),
                   startFrame: placesWindows ? nil : tracker.windows[id]?.knownFrame))
        if side != nil { outlineSlot(animated: false) }
    }

    private func start(_ d: Drag) {
        drag = d
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        drag?.timer = timer
        perfLog.notice("drag of \(d.id) from the \(d.fromTile ? "sidebar" : "main area", privacy: .public)")
    }

    // MARK: - Move

    private func tick() {
        guard let d = drag else { return }
        guard tracker.windows[d.id] != nil else { cancelDrag(); return }
        let p = Self.pointer
        if d.fromTile || d.hidden {
            let scale = d.scale + ((d.group == nil ? 1 : 0.5) - d.scale) * 0.2   // eased, 120 steps a second
            drag?.scale = scale
            dragOverlay.movePicture(to: pictureFrame(at: p, CGSize(width: d.size.width * scale, height: d.size.height * scale)))
        }
        let place = place(at: p, before: d.place)
        if place != d.place {
            drag?.place = place
            offerGroup(nil)
            if d.fromTile { previewDrop(place) } else { moveOut(place, from: d.place) }
        }
        if d.fromTile, place == .sidebar { dragOverTiles(at: p) }
        if d.fromTile, place != .sidebar, !placesWindows { outlineLanding(at: p) }
        if !d.fromTile, place == .sidebar, isManual {
            sidebar.scrollNearEnds(p)
            reorder(at: p, over: sidebar.tile(at: p, excluding: d.id).map { ($0.id, $0.along) })
        }
        if NSEvent.pressedMouseButtons & 1 == 0 { drop(at: p) }
    }

    /// A tile over the sidebar: on another tile it offers to form a group. In the manual order only the
    /// tile's middle half does, and its ends move the dragged tile before or after it.
    private func dragOverTiles(at p: CGPoint) {
        guard let d = drag else { return }
        sidebar.scrollNearEnds(p)
        let tile = sidebar.tile(at: p, excluding: d.id)
        if let tile, !isManual || (0.25..<0.75).contains(tile.along), mayGroup(d.id, tile.id) {
            if d.over?.id != tile.id {
                drag?.over = (tile.id, .now)
                offerGroup(nil)
            } else if let since = d.over?.since, ContinuousClock.now - since > Self.groupDelay {
                // The widths are tried only now: that resizes the windows.
                let fits = takesHalf(d.id) && takesHalf(tile.id)
                offerGroup(fits ? (tile.id, tile.side) : nil)
            }
            return
        }
        drag?.over = nil
        offerGroup(nil)
        if isManual { reorder(at: p, over: tile.map { ($0.id, $0.along) }) }
    }

    /// Two single windows, neither known to be too wide for half the main area.
    func mayGroup(_ a: UInt32, _ b: UInt32) -> Bool {
        [a, b].allSatisfy { id in
            pairs.pair(of: id) == nil && (!placesWindows || triedWidths[id].map { abs($0.asked - halfWidth) >= 1 || $0.got <= halfWidth + Self.widthSlack } ?? true)
        }
    }

    /// Outlines the half of the other tile the dragged window would take. If one of the two is the
    /// active window, it makes room in the main area as well.
    private func offerGroup(_ group: (id: UInt32, side: Side)?) {
        guard let d = drag, d.group?.id != group?.id || d.group?.side != group?.side else { return }
        drag?.group = group
        if let group, let picture = sidebar.tileFrame(group.id, wholeTile: true) {
            dragOverlay.outline(LayoutEngine.half(of: picture, group.side, gap: SidebarPanel.pairGap), animated: true)
        } else {
            dragOverlay.outline(nil, animated: false)
        }
        guard let active = activeID, pairs.pair(of: active) == nil else { return }
        let slot: PreviewSlot? = group.flatMap { $0.id == active ? .half($0.side.opposite) : d.id == active ? .half($0.side) : nil }
        guard slot != nil || preview[active] != nil else { return }
        preview[active] = slot
        arrange(active)
    }

    /// Manual order: the dragged tile's empty place follows the pointer, and the others make room.
    private func reorder(at p: CGPoint, over tile: (id: UInt32, along: CGFloat)?) {
        guard let d = drag else { return }
        let others = sidebar.orderedIDs.filter { $0 != d.id }
        let slot = tile.flatMap { t in others.firstIndex(of: t.id).map { t.along < 0.5 ? $0 : $0 + 1 } } ?? sidebar.slot(at: p, excluding: d.id)
        guard let now = sidebar.orderedIDs.firstIndex(of: d.id), now != slot else { return }
        if d.orderBefore == nil { drag?.orderBefore = manualOrder }
        placeInManualOrder(pairs.members(with: d.id), at: slot)
        relayoutSidebar(springSpeed: springSpeed)
    }

    /// Moves a tile's windows to place `slot` among the other tiles.
    func placeInManualOrder(_ windows: [UInt32], at slot: Int) {
        let others = sidebar.orderedIDs.filter { !windows.contains($0) }
        manualOrder.move(windows, before: others.indices.contains(slot) ? pairs.members(with: others[slot]) : [])
    }

    /// Tile drag: the active window makes room on the side away from the pointer.
    private func previewDrop(_ place: Drag.Place) {
        if let d = drag, !d.leftSidebar, place != .sidebar {
            drag?.leftSidebar = true
            if activeIDs.contains(d.id) { drag?.refused = true; return }
            // A pair takes over the whole main area, like a window too wide to share it.
            drag?.fits = pairs.pair(of: d.id) == nil && (activeID == nil || takesHalf(d.id))
        }
        guard let d = drag, !activeIDs.contains(d.id) else { return }
        if let id = activeID, pairs.pair(of: id) == nil {
            switch place {
            case .half(let side) where d.fits && !d.refused:
                if takesHalf(id) { preview[id] = .half(side.opposite) } else { drag?.refused = true; preview[id] = nil }
            default: preview[id] = nil
            }
            arrange(id)
        }
        outlineSlot(animated: true)
    }

    /// Window drag: the pair's other window swaps sides with it, or fills the main area while the
    /// dragged one is over the sidebar.
    private func moveOut(_ place: Drag.Place, from before: Drag.Place) {
        guard let d = drag, let w = tracker.windows[d.id] else { return }
        let other = d.partner.flatMap { tracker.windows[$0] == nil ? nil : $0 }
        switch place {
        case .sidebar:
            if let other {
                pairs.remove(d.id)
                activeID = other
                arrange(other)
            }
            if isManual {   // its tile's empty place shows where it would go
                relayoutSidebar(springSpeed: springSpeed)
                sidebar.setTileHidden(d.id, true)
            }
            // Its app is hidden and the picture takes over: the drag goes on, and macOS keeps
            // moving the hidden window along. A window that can't be hidden this way slides
            // under the sidebar until the release.
            if canHideApp(of: w) {
                drag?.hidden = true
                dragOverlay.showPicture(d.image, at: pictureFrame(at: Self.pointer, d.size))
                if let other { tracker.windows[other]?.bringBack() } else { activateFinder() }
                NSRunningApplication(processIdentifier: w.pid)?.hide()
            }
        case .half(let side):
            if d.hidden {
                drag?.hidden = false
                w.bringBack()
                dragOverlay.hidePicture()
            }
            // Left where the user moves it, it changes sides only at the release (`orderPairByPlace`).
            guard placesWindows || before == .sidebar else { return }
            if let other {
                pairs.join(d.id, at: side, with: other)
                activeID = d.id
                if isManual, before == .sidebar { manualOrder.move(d.id, after: other) }
                arrange(other)
            }
            if isManual, before == .sidebar { sidebar.revealAllTiles() }
            relayoutSidebar(springSpeed: springSpeed)   // the active pair's tile, if shown, swaps its pictures too
        }
        outlineSlot(animated: true)
    }

    /// Outlines where the dragged window would land.
    private func outlineSlot(animated: Bool) {
        guard placesWindows, let d = drag, case .half(let side) = d.place, !d.refused else { dragOverlay.outline(nil, animated: false); return }
        let half = LayoutEngine.half(of: layout.content, side, gap: store.settings.groupGap)
        if d.fromTile {
            dragOverlay.outline(activeID == nil || !d.fits ? layout.content : half, animated: animated)
        } else if pairs.pair(of: d.id) != nil {
            dragOverlay.outline(half, behind: d.id, animated: animated)
        }
    }

    /// "Keep maximised" off: outlines where the dragged tile's window would open. A pair opens where
    /// its windows are.
    private func outlineLanding(at p: CGPoint) {
        guard let d = drag, !d.refused, pairs.pair(of: d.id) == nil, let frame = landingFrame(d.id, at: p), frame != d.landing else { return }
        drag?.landing = frame
        dragOverlay.outline(frame, animated: false)
    }

    /// The window at its own size, centred under the pointer like its picture.
    private func landingFrame(_ id: UInt32, at p: CGPoint) -> CGRect? {
        (tracker.windows[id]?.knownFrame?.size).map { LayoutEngine.dropped($0, at: p, below: ScreenGeometry.usableArea.minY) }
    }

    /// "Keep maximised" off: which of a pair's windows is left and which right follows from where they are.
    private func sideByPlace(_ id: UInt32, beside other: UInt32) -> Side? {
        guard let a = tracker.windows[id].map(targetFrame), let b = tracker.windows[other].map(targetFrame) else { return nil }
        return a.midX < b.midX ? .left : .right
    }

    private func orderPairByPlace(_ id: UInt32) {
        guard !placesWindows, let pair = pairs.pair(of: id) else { return }
        let other = pair.other(than: id)
        guard let side = sideByPlace(id, beside: other), side != pair.side(of: id) else { return }
        pairs.join(id, at: side, with: other)
        if isManual { manualOrder.swap(id, other) }
        relayoutSidebar(springSpeed: springSpeed)
    }

    /// Moves an active window to where it belongs now. Growing happens at once; shrinking too, and
    /// then the window slides to its side.
    func arrange(_ id: UInt32) {
        guard placesWindows, let w = tracker.windows[id] else { return }
        let target = targetFrame(for: w)
        let from = slider.frame(of: id) ?? w.liveFrame ?? target
        slider.stop(id)
        tracker.setKnownFrame(id, target)
        guard let speed = springSpeed, target.width <= from.width + 2, abs(target.minX - from.minX) > 2 else {
            w.setFrame(target)
            return
        }
        if target.width < from.width - 2 { w.setFrame(CGRect(origin: CGPoint(x: from.minX, y: target.minY), size: target.size)) }
        slider.slide(w, from: from.minX, to: target, speed: speed)
    }

    // MARK: - End

    private func finishDrag() -> Drag? {
        guard let d = drag else { return nil }
        d.timer?.invalidate()
        if let e = d.escape { NSEvent.removeMonitor(e) }
        drag = nil
        preview = [:]
        dragOverlay.clear()
        if changedDuringDrag {   // once the pictures have landed
            changedDuringDrag = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in if self?.running == true { self?.windowsChanged() } }
        }
        return d
    }

    private func drop(at p: CGPoint) {
        guard let d = finishDrag() else { return }
        let from = pictureFrame(at: p, CGSize(width: d.size.width * d.scale, height: d.size.height * d.scale))
        perfLog.notice("dropped \(d.id) at \(String(describing: d.place), privacy: .public)")
        switch (d.fromTile, d.place) {
        case (true, .half(let side)) where !d.refused:
            let landing = placesWindows || pairs.pair(of: d.id) != nil ? nil : landingFrame(d.id, at: p)
            if let landing {
                pendingOrigins[d.id] = landing.origin
                tracker.windows[d.id]?.setOrigin(landing.origin)   // out of sight still; repeated once it is shown
            }
            dropTile(d, side, from: from, landing: landing)
        case (true, .sidebar) where d.group != nil: dropOnTile(d, d.group!.id, d.group!.side, from: from)
        // Never left the sidebar and released on its own tile: a click whose pointer slipped.
        case (true, .sidebar) where !d.leftSidebar && d.orderBefore == nil && sidebar.isOnTile(d.id, p): activate(d.id, from: from)
        case (true, _): flyBack(d, from: from)
        // Counted without the window's own tile, if it has one; its former pair's stays, for the other window.
        case (false, .sidebar): dropInSidebar(d, from: from, slot: sidebar.slot(at: p, excluding: isManual || d.partner == nil ? d.id : nil))
        case (false, .half): settle(d)
        }
    }

    /// Stops the drag without a drop: a tile goes back, a window stays in the main area.
    func cancelDrag() {
        guard let p = drag.map({ pictureFrame(at: Self.pointer, $0.size) }), let d = finishDrag() else { return }
        if let before = d.orderBefore {
            manualOrder = before
            relayoutSidebar(springSpeed: springSpeed)
        }
        if d.fromTile { flyBack(d, from: p); return }
        if d.place == .sidebar, let other = d.partner, tracker.windows[d.id] != nil { pairs.join(d.id, at: .left, with: other) }
        settle(d)
    }

    /// - Parameter landing: with "Keep maximised" off, where the window was dropped in the main area.
    private func dropTile(_ d: Drag, _ side: Side, from: CGRect, landing: CGRect? = nil) {
        // Nothing to share with, or too wide to share: it takes over the whole main area.
        guard let active = activeID, d.fits else { activate(d.id, from: from); return }
        let t0 = ContinuousClock.now
        let image = picture(d.id)
        var leaving: [UInt32] = []
        if placesWindows { for id in [d.id, active] where pairs.pair(of: id) == nil { thumbnails.willGroup(id) } }
        if let pair = pairs.pair(of: active) {
            // It swaps places with the window under the pointer.
            let pointer = CGPoint(x: from.midX, y: from.midY)
            let under = placesWindows ? nil : [active, pair.other(than: active)].first { tracker.windows[$0]?.knownFrame?.contains(pointer) == true }
            let out = under ?? pair.window(at: side), stays = pair.other(than: out)
            leaving = [out]
            pairs.join(d.id, at: landing == nil ? side : sideByPlace(d.id, beside: stays) ?? side, with: stays)
            stripOrder = WindowSorting.swap(d.id, out, in: stripOrder)
            if isManual { manualOrder.swap(d.id, out) }
            thumbnails.didLeaveGroup(out)
            Task {   // once it is out of sight, it gets its full size back
                try? await Task.sleep(for: .milliseconds(700))
                await placeHidden(out)
                if !activeIDs.contains(out) { await thumbnails.refresh(out) }
            }
        } else {
            pairs.join(d.id, at: landing == nil ? side : sideByPlace(d.id, beside: active) ?? side, with: active)
            stripOrder.removeAll { $0 == d.id }   // the pair's tile takes the active window's place, if any
            if isManual { manualOrder.move(d.id, after: active) }
        }
        clicked = (d.id, t0)
        markActive(d.id)
        sidebar.revealAllTiles()
        relayoutSidebar(springSpeed: springSpeed)
        transition(to: d.id, arriving: [Arrival(id: d.id, image: image, from: from)], leaving: leaving, started: t0)
    }

    /// A tile dropped on another one: the two form a group, in that tile's place. It stays in the
    /// sidebar, unless one of them is the active window: then the other joins it in the main area.
    func dropOnTile(_ d: Drag, _ other: UInt32, _ side: Side, from: CGRect) {
        if activeID == other { dropTile(d, side, from: from); return }
        if activeID == d.id {
            if isManual { manualOrder.move(d.id, after: other) }
            stripOrder = WindowSorting.swap(d.id, other, in: stripOrder)
            let image = picture(other)
            let start = sidebar.tileFrame(other, fitting: image.map { CGSize(width: $0.width, height: $0.height) }) ?? from
            dropTile(Drag(id: other, fromTile: true, image: image, size: start.size, place: .sidebar), side.opposite, from: start)
            return
        }
        if placesWindows { for id in [d.id, other] { thumbnails.willGroup(id) } }
        pairs.join(d.id, at: side, with: other)
        stripOrder.removeAll { $0 == d.id }
        if isManual { manualOrder.move(d.id, after: other) }
        sidebar.revealAllTiles()
        relayoutSidebar(springSpeed: springSpeed)
        if springSpeed != nil, let image = d.image,
           let to = sidebar.tileFrame(d.id, fitting: CGSize(width: image.width, height: image.height)) {
            let speed = store.settings.animationSpeed.speed
            sidebar.setTileHidden(d.id, true)
            animator.play([.init(image: image, from: from, to: to, fromRadius: SidebarPanel.tileCornerRadius,
                                 toRadius: SidebarPanel.tileCornerRadius, fromShadow: 0.35, toShadow: 0)], speed: speed) {}
            clearFlights(after: SwitchAnimator.handover(speed: speed).done, revealing: [d.id])
        }
        // They are out of sight: take their halves now, so the tile shows them as they will open.
        for id in [d.id, other] {
            Task {
                await placeHidden(id)
                if !activeIDs.contains(id) { await thumbnails.refresh(id) }
            }
        }
    }

    /// The split button on a pair's tile: two tiles again, left before right, in its place. If the pair is
    /// active, the focused window keeps the main area and the other one goes to the sidebar.
    func split(_ id: UInt32) {
        guard running, drag == nil, let pair = pairs.pair(of: id) else { return }
        landPendingSwitch()
        perfLog.notice("split \(pair.left) and \(pair.right)")
        if isManual { manualOrder.move(pair.right, after: pair.left) }
        if let active = activeID, pair.contains(active) {
            let out = pair.other(than: active), image = picture(out)
            let from = tracker.windows[out]?.knownFrame ?? layout.content
            let place = sidebar.orderedIDs.firstIndex(of: pair.left) ?? 0
            pairs.remove(out)
            var d = Drag(id: out, fromTile: false, image: image, size: sidebar.pictureSize, place: .sidebar, partner: active)
            d.orderBefore = manualOrder   // it has its place already
            dropInSidebar(d, from: from, slot: out == pair.left ? place : place + 1)
            return
        }
        pairs.remove(id)
        if let i = stripOrder.firstIndex(of: pair.left) { stripOrder = WindowSorting.insert(pair.right, at: i + 1, in: stripOrder) }
        for member in pair.members {
            thumbnails.didLeaveGroup(member)
            Task {
                await placeHidden(member)
                if !activeIDs.contains(member) { await thumbnails.refresh(member) }
            }
        }
        relayoutSidebar(springSpeed: springSpeed)
    }

    /// The tile's picture returns to its tile; the active window has the main area again.
    private func flyBack(_ d: Drag, from: CGRect) {
        if let id = activeID { arrange(id) }
        guard springSpeed != nil, let image = d.image, tracker.windows[d.id] != nil,
              let to = sidebar.tileFrame(d.id, fitting: CGSize(width: image.width, height: image.height), wholeTile: true) else {
            sidebar.revealAllTiles()
            return
        }
        let speed = store.settings.animationSpeed.speed
        animator.play([.init(image: image, from: from, to: to, fromRadius: SidebarPanel.tileCornerRadius,
                             toRadius: SidebarPanel.tileCornerRadius, fromShadow: 0.35, toShadow: 0)], speed: speed) {}
        clearFlights(after: SwitchAnimator.handover(speed: speed).done, revealing: pairs.members(with: d.id))
    }

    /// An active window was dropped on the sidebar: it becomes a tile. Its pair's other window
    /// keeps the main area; a window that was alone is folded.
    private func dropInSidebar(_ d: Drag, from: CGRect, slot: Int) {
        let start = d.hidden ? from : tracker.windows[d.id]?.liveFrame ?? from
        if let before = d.startFrame { pendingOrigins[d.id] = before.origin }
        guard let other = d.partner, tracker.windows[other] != nil else {
            fold(from: start, slot: slot)
            straighten(d)
            return
        }
        clicked = (other, .now)
        markActive(other)
        thumbnails.didLeaveGroup(d.id)
        stripOrder = WindowSorting.replace(d.id, with: other, in: stripOrder)   // the pair's place, if it had one
        if store.settings.ordering == .stageManager { stripOrder = WindowSorting.insert(d.id, at: slot, in: stripOrder) }
        if isManual, d.orderBefore == nil { placeInManualOrder([d.id], at: slot) }
        sidebar.revealAllTiles()
        relayoutSidebar(springSpeed: springSpeed)
        if springSpeed != nil, let image = d.image,
           let to = sidebar.tileFrame(d.id, fitting: CGSize(width: image.width, height: image.height)) {
            let speed = store.settings.animationSpeed.speed
            sidebar.setTileHidden(d.id, true)
            animator.play([.init(image: image, from: start, to: to, fromRadius: SidebarPanel.tileCornerRadius,
                                 toRadius: SidebarPanel.tileCornerRadius, fromShadow: 0.35, toShadow: 0)], speed: speed) {}
            clearFlights(after: SwitchAnimator.handover(speed: speed).done, revealing: [d.id])
        }
        tracker.windows[other]?.bringBack()
        if let w = tracker.windows[d.id] { putAway(w) }
        straighten(d)
        reconcile(other, check: 0)
    }

    /// The drag left the window half off the screen. Once it is out of sight it is sent back to where
    /// it will be shown next (the window server follows when its app is shown); with "Keep maximised"
    /// off, to where it was before the drag, or it would come back under the sidebar.
    ///
    /// An app hidden during the drag doesn't know that macOS moved its window along: it reports the
    /// old place, and ignores being sent there. So the window is moved by a point first.
    private func straighten(_ d: Drag) {
        Task {
            try? await Task.sleep(for: .milliseconds(d.hidden ? 300 : 600))
            guard running, drag?.id != d.id, !activeIDs.contains(d.id), let w = tracker.windows[d.id],
                  placesWindows || pendingOrigins[d.id] != nil else { return }
            let target = targetFrame(for: w)
            w.setOrigin(CGPoint(x: target.minX + 1, y: target.minY + 1))
            await placeHidden(d.id)
            await thumbnails.refresh(d.id)
        }
    }

    /// Sends a window that is out of sight to where it will be shown next, until it is there: a hidden
    /// Chromium window takes a move but drops a resize that comes right after it.
    private func placeHidden(_ id: UInt32) async {
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(150))   // also lets it redraw
            guard running, drag?.id != id, !activeIDs.contains(id), let w = tracker.windows[id], let live = w.liveFrame else { return }
            tracker.setKnownFrame(id, live)
            guard placesWindows else {
                guard let origin = pendingOrigins[id] else { return }
                if Self.isAt(origin, live) { pendingOrigins[id] = nil; return }
                w.setOrigin(origin)
                continue
            }
            let target = targetFrame(for: w)
            if live.integral == target.integral { return }
            w.setFrame(target)
        }
        perfLog.notice("\(id) doesn't take its frame while out of sight")
    }

    /// A window dropped in the main area goes where it belongs.
    private func settle(_ d: Drag) {
        clicked = (d.id, .now)
        if d.hidden { tracker.windows[d.id]?.bringBack() }
        markActive(d.id)
        for id in activeIDs where !placesWindows { if let live = tracker.windows[id]?.liveFrame { tracker.setKnownFrame(id, live) } }
        orderPairByPlace(d.id)
        for id in activeIDs where !slider.isMoving(id) { reconcile(id, check: 0) }
    }
}

/// Slides real windows sideways with AX, on the switch animation's spring.
@MainActor
final class WindowSlider {
    private struct Slide { let window: ManagedWindow; let from: CGFloat; let to: CGRect; let start: Double; let omega: Double; var x: CGFloat }
    private var slides: [UInt32: Slide] = [:]
    private var timer: Timer?

    func isMoving(_ id: UInt32) -> Bool { slides[id] != nil }

    /// Where a sliding window is now; nil if it isn't sliding.
    func frame(of id: UInt32) -> CGRect? {
        slides[id].map { CGRect(x: $0.x, y: $0.to.minY, width: $0.to.width, height: $0.to.height) }
    }

    func stop(_ id: UInt32) { slides[id] = nil }

    func slide(_ w: ManagedWindow, from: CGFloat, to: CGRect, speed: Double) {
        slides[w.windowID] = Slide(window: w, from: from, to: to, start: CACurrentMediaTime(),
                                   omega: SwitchAnimator.spring(speed: speed).stiffness.squareRoot() * 1.5, x: from)
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        for (id, s) in slides {
            let wt = s.omega * (CACurrentMediaTime() - s.start)
            let left = (1 + wt) * exp(-wt)   // critically damped: the share of the way still to go
            if left < 0.002 {
                slides[id] = nil
                // Only the position: the size is already set, and Chromium answers another resize
                // right after a move by going back to the place before it (2 pt short).
                s.window.setOrigin(s.to.origin)
            } else {
                let x = (s.to.minX + (s.from - s.to.minX) * left).rounded()
                slides[id]?.x = x
                s.window.setOrigin(CGPoint(x: x, y: s.to.minY))
            }
        }
        if slides.isEmpty { timer?.invalidate(); timer = nil }
    }
}
