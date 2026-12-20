import AppKit
import SwiftUI

/// What a sidebar tile displays.
struct TileModel {
    /// One of the tile's windows: a single window has one part, a pair two (left, right).
    struct Part {
        let windowID: UInt32
        let icon: NSImage?
        /// Its app's Dock badge; empty for a dot, nil for none.
        var badge: String?
    }
    /// The tile's ID: its first window's.
    var windowID: UInt32 { parts[0].windowID }
    let parts: [Part]
    let title: String
    let isActive: Bool
}

/// The window strip: a borderless, non-activating, transparent panel with a scrollable column
/// (or row) of tiles.
@MainActor
final class SidebarPanel {
    var onClick: ((UInt32) -> Void)?
    var onHover: ((UInt32) -> Void)?
    /// Called when a tile's close or split button is clicked.
    var onButton: ((TileAction) -> Void)? {
        didSet { (panel as? SidebarNSPanel)?.onButton = onButton }
    }
    /// Called when a tile is dragged.
    var onDrag: ((UInt32) -> Void)? {
        didSet { (panel as? SidebarNSPanel)?.onTileDrag = onDrag }
    }
    /// Called when the pointer enters the sidebar: a switch is likely.
    var onPointerEnter: (() -> Void)?
    /// Called on a press on the sidebar's empty space (not on a tile).
    var onEmptyClick: (() -> Void)? {
        didSet { (panel as? SidebarNSPanel)?.onEmptyPress = onEmptyClick }
    }

    private let panel: NSPanel
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private let pointerWatcher = PointerWatcher()
    private var tiles: [UInt32: TileView] = [:]
    private var order: [UInt32] = []
    /// Where each tile is going (document coordinates). A sliding tile's view reports where it
    /// is now, so flights aim at this instead.
    private var destinations: [UInt32: NSRect] = [:]
    /// The tile each window is in (a pair's two windows share one).
    private var tileOf: [UInt32: UInt32] = [:]
    private var vertical = true
    /// Whether the picture under the pointer grows smoothly (off with the animations).
    var animatesHover = true

    init() {
        panel = SidebarNSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating      // below the menu bar and the Dock, which cover the strip's ends
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        panel.isMovable = false
        // A transparent window lets clicks through wherever its pixels are clear, e.g. a tile
        // whose picture is hidden while a flying picture lands in it: those clicks went to the
        // desktop. Set explicitly, the whole panel takes them.
        panel.ignoresMouseEvents = false

        scroll.drawsBackground = false
        // `LayoutEngine` leaves the room at the ends itself; AppKit must not add its own for the notch.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        panel.contentView = scroll
        (panel as? SidebarNSPanel)?.tileAt = { [weak self] point in
            guard let self else { return nil }
            let p = self.document.convert(point, from: nil)
            guard let id = self.order.first(where: { self.destinations[$0]?.contains(p) == true }) else { return nil }
            return self.tiles[id]
        }
        (panel as? SidebarNSPanel)?.buttonAt = { [weak self] point in
            self?.hit(point).flatMap { $0.tile.button(at: $0.point) }
        }
        pointerWatcher.onMove = { [weak self] in self?.updateHover() }
        // Scrolling moves other tiles under a resting pointer.
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }
        // A tracking area owned by a plain object: no extra view in the hierarchy.
        pointerWatcher.onEnter = { [weak self] in self?.onPointerEnter?() }
        scroll.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                             owner: pointerWatcher))
    }

    /// The tile at a point in window coordinates, and the point in the tile's own coordinates once
    /// it has arrived where it is going (like clicks, see `SidebarNSPanel`).
    private func hit(_ point: NSPoint) -> (tile: TileView, point: NSPoint)? {
        let p = document.convert(point, from: nil)
        guard let id = order.first(where: { destinations[$0]?.contains(p) == true }),
              let tile = tiles[id], let frame = destinations[id] else { return nil }
        return (tile, NSPoint(x: p.x - frame.minX, y: frame.maxY - p.y))   // the document is flipped, tiles aren't
    }

    /// Enlarges the picture of the tile under the pointer and shows its buttons, and only those.
    private func updateHover() {
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }   // a click or drag is under way
        let point = panel.mouseLocationOutsideOfEventStream
        let inside = panel.isVisible && scroll.frame.contains(point)
        let hovered = inside ? hit(point) : nil
        let animated = animatesHover && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for tile in tiles.values {
            let on = tile === hovered?.tile
            tile.hover(at: on ? hovered?.point : nil, room: on ? room(around: tile.windowID) : 0, animated: animated)
        }
    }

    /// Space between a tile's picture and the sidebar's edges: a picture growing past them would be cut off.
    private func room(around id: UInt32) -> CGFloat {
        guard let f = destinations[id] else { return 0 }
        let size = document.frame.size
        return max(0, min(f.minX, size.width - f.maxX, f.minY, size.height - f.maxY + TileView.labelHeight))
    }

    /// Places the panel; `frame` is in AX coordinates, nil hides the sidebar.
    func setFrame(_ frame: CGRect?, vertical: Bool) {
        guard let frame, frame.width > 0, frame.height > 0 else { panel.orderOut(nil); return }
        self.vertical = vertical
        scroll.hasVerticalScroller = vertical
        scroll.hasHorizontalScroller = !vertical
        panel.setFrame(ScreenGeometry.toAppKit(frame), display: true)
        panel.orderFrontRegardless()
    }

    /// Rebuilds the tiles. `aspect` is the content area's width/height, so tiles look like the windows.
    /// - Parameter springSpeed: when set, tiles that change place slide there on the switch
    ///   animation's spring (same constants as `SwitchAnimator`), so the eye can follow.
    func update(_ models: [TileModel], padding: Insets, gap: Double, aspect: Double, covered: Insets = Insets(),
                springSpeed: Double? = nil, contents: (UInt32) -> Any?) {
        tileOf = Dictionary(models.flatMap { m in m.parts.map { ($0.windowID, m.windowID) } }, uniquingKeysWith: { a, _ in a })
        let ids = models.map(\.windowID)
        for (id, view) in tiles where !ids.contains(id) { view.removeFromSuperview(); tiles[id] = nil }
        order = ids
        let size = scroll.contentSize
        let (frames, length) = LayoutEngine.tiles(count: models.count, sidebarSize: size, vertical: vertical,
                                                  padding: padding, gap: gap, aspect: aspect,
                                                  labelHeight: TileView.labelHeight + 2, covered: covered)
        document.frame = vertical ? NSRect(x: 0, y: 0, width: size.width, height: length)
                                  : NSRect(x: 0, y: 0, width: length, height: size.height)
        destinations = Dictionary(uniqueKeysWithValues: zip(models.map(\.windowID), frames))
        for (model, frame) in zip(models, frames) {
            let view = tiles[model.windowID] ?? {
                let v = TileView(windowID: model.windowID)
                v.onClick = { [weak self] id in self?.onClick?(id) }
                v.onHover = { [weak self] id in self?.onHover?(id) }
                document.addSubview(v)
                tiles[model.windowID] = v
                return v
            }()
            if let speed = springSpeed, view.frame != .zero, view.frame != frame {
                let k = SwitchAnimator.spring(speed: speed)
                NSAnimationContext.animate(.interpolatingSpring(mass: 1, stiffness: k.stiffness, damping: k.damping)) {
                    view.frame = frame
                }
            } else {
                view.frame = frame
            }
            view.configure(model)
            for part in model.parts { view.setThumbnail(part.windowID, contents(part.windowID)) }
        }
        updateHover()   // another tile may be under the pointer now
    }

    func setThumbnail(_ id: UInt32, _ contents: Any?) { tile(of: id)?.setThumbnail(id, contents) }

    func setBadge(_ id: UInt32, _ label: String?) { tile(of: id)?.setBadge(id, label) }

    private func tile(of id: UInt32) -> TileView? { tileOf[id].flatMap { tiles[$0] } }

    static var pairGap: CGFloat { TileView.pairGap }
    /// Corner radius of a tile's picture; flights end on it.
    static var tileCornerRadius: CGFloat { TileView.cornerRadius }

    /// Window IDs in display order.
    var orderedIDs: [UInt32] { order }

    /// Hides a tile's picture (its title stays) while a picture is flying into it, so the
    /// flying picture becomes the tile's.
    func setTileHidden(_ id: UInt32, _ hidden: Bool) {
        tile(of: id)?.setPictureHidden(hidden, of: id)
        if !hidden { updateHover() }   // the pointer may be on it: it grows only now
    }

    func revealAllTiles() {
        tiles.values.forEach { $0.setPictureHidden(false) }
        updateHover()
    }

    var windowNumber: Int { panel.windowNumber }

    /// The tile at `point` (AX coordinates) other than `dragged`, how far along the strip the point is
    /// in it (0…1), and which half it is in.
    func tile(at point: CGPoint, excluding dragged: UInt32) -> (id: UInt32, along: CGFloat, side: Side)? {
        let p = documentPoint(point)
        guard let id = order.first(where: { $0 != dragged && destinations[$0]?.contains(p) == true }), let frame = destinations[id] else { return nil }
        let along = vertical ? (p.y - frame.minY) / frame.height : (p.x - frame.minX) / frame.width
        return (id, along, p.x < frame.midX ? .left : .right)
    }

    /// Whether `point` (AX coordinates) is on the tile of window `id`.
    func isOnTile(_ id: UInt32, _ point: CGPoint) -> Bool {
        guard let tileID = tileOf[id], let frame = destinations[tileID] else { return false }
        return frame.contains(documentPoint(point))
    }

    private func documentPoint(_ point: CGPoint) -> NSPoint {
        document.convert(panel.convertPoint(fromScreen: ScreenGeometry.toAppKit(CGRect(origin: point, size: .zero)).origin), from: nil)
    }

    /// Where in the strip a window dropped at `point` (AX coordinates) goes, counted without the
    /// tile `dragged`.
    func slot(at point: CGPoint, excluding dragged: UInt32? = nil) -> Int {
        let p = documentPoint(point)
        return order.filter { $0 != dragged }.count { id in destinations[id].map { vertical ? $0.midY < p.y : $0.midX < p.x } ?? false }
    }

    /// Scrolls on while a tile is dragged near either end of a strip that doesn't fit. Called for
    /// every step of the drag (120 a second).
    func scrollNearEnds(_ point: CGPoint) {
        let clip = scroll.contentView, p = scroll.convert(panel.convertPoint(fromScreen: ScreenGeometry.toAppKit(CGRect(origin: point, size: .zero)).origin), from: nil)
        let length = vertical ? clip.bounds.height : clip.bounds.width
        let limit = (vertical ? document.frame.height : document.frame.width) - length
        guard limit > 0 else { return }
        let along = vertical ? (scroll.isFlipped ? p.y : scroll.bounds.height - p.y) : p.x
        let step: CGFloat = along < Self.scrollZone ? -5 : along > length - Self.scrollZone ? 5 : 0
        let now = vertical ? clip.bounds.minY : clip.bounds.minX, next = min(max(now + step, 0), limit)
        guard next != now else { return }
        clip.scroll(to: vertical ? NSPoint(x: 0, y: next) : NSPoint(x: next, y: 0))
        scroll.reflectScrolledClipView(clip)
    }
    /// Reaches past the menu bar and the Dock, which cover the strip's ends.
    private static let scrollZone: CGFloat = 110

    /// The picture size of a tile, for a window that has none.
    var pictureSize: CGSize {
        let tile = destinations.values.first?.size ?? CGSize(width: 180, height: 138)
        return CGSize(width: tile.width, height: max(1, tile.height - TileView.labelHeight - 2))
    }

    /// Every tile's on-screen frame in display order (diagnostics).
    var debugTileFrames: String {
        order.compactMap { id in tileFrame(id).map { "\(id)@y\(Int($0.minY))" } }.joined(separator: " ")
    }

    /// A tile's frame on screen, in AX coordinates (top-left origin), clipped to the visible
    /// part of the sidebar; nil if it has no tile or the sidebar is hidden.
    /// - Parameter fitting: the picture's size; the rect is then the aspect-fit rect the tile
    ///   draws that picture in, so a flying picture ends (or starts) exactly on the tile's own.
    /// - Parameter wholeTile: for a pair, both pictures' area instead of that of window `id`.
    /// - Parameter asShown: with the growth under the pointer, for a picture that starts there or lands on
    ///   a tile that still shows its own. Other landings find the tile empty, and an empty tile isn't enlarged.
    func tileFrame(_ id: UInt32, fitting size: CGSize? = nil, wholeTile: Bool = false, asShown: Bool = false) -> CGRect? {
        guard panel.isVisible, let tileID = tileOf[id], let dest = destinations[tileID] else { return nil }
        // The picture part of the tile: everything above the title line (document is flipped).
        var picture = NSRect(x: dest.minX, y: dest.minY, width: dest.width, height: max(0, dest.height - TileView.labelHeight - 2))
        if asShown, let view = tiles[tileID] { picture = view.enlarged(picture) }
        if !wholeTile, let view = tiles[tileID] { picture = view.area(of: id, in: picture) }
        if let size { picture = LayoutEngine.aspectFit(size, in: picture) }
        let onScreen = panel.convertToScreen(document.convert(picture, to: nil))
        return ScreenGeometry.toAX(onScreen)
    }
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Routes every press to the tile under the pointer itself.
///
/// AppKit sends all clicks of a multi-click sequence (clickCount 2, 3, …) to the view that got
/// the first one, so rapid clicks moving from tile to tile all went to the first tile — by then
/// the active window — and did nothing (measured: clickCount up to 10, every press to one tile).
private final class SidebarNSPanel: NSPanel {
    /// The tile under a point in window coordinates.
    var tileAt: ((NSPoint) -> TileView?)?
    var onEmptyPress: (() -> Void)?
    /// What the button at a point in window coordinates does.
    var buttonAt: ((NSPoint) -> TileAction?)?
    var onButton: ((TileAction) -> Void)?
    /// The pressed button: the release on it does it.
    private var pressed: TileAction?
    private var lastButton: TimeInterval = 0
    /// The tiles move after a close or split, so the second click of a double-click would hit something else:
    /// another close button, or empty space, which folds the active window. It is ignored.
    private static let buttonPause: TimeInterval = 0.5
    /// Called once when a pressed tile moves further than `dragSlack`.
    var onTileDrag: ((UInt32) -> Void)?
    /// The pressed tile: the release switches to it, unless the press became a drag.
    private var held: (tile: TileView, at: NSPoint, since: TimeInterval)?
    private static let dragSlack: CGFloat = 4

    /// The strip reaches behind the menu bar; AppKit would push it below.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        // Hit-test against where tiles are going, not their views: a sliding tile's view still
        // reports its old frame, so the click would go to the tile that used to be there.
        if event.type == .leftMouseDown {
            held = nil
            pressed = nil
            if event.clickCount > 1, event.timestamp - lastButton < Self.buttonPause { return }
            pressed = buttonAt?(event.locationInWindow)
            if pressed != nil { return }
            guard let tile = tileAt?(event.locationInWindow) else {
                onEmptyPress?()   // like a click on the desktop
                return
            }
            held = (tile, event.locationInWindow, event.timestamp)
            return
        }
        if let action = pressed, event.type == .leftMouseUp {
            pressed = nil
            if buttonAt?(event.locationInWindow) == action { lastButton = event.timestamp; onButton?(action) }
            return
        }
        if let held {
            if event.type == .leftMouseDragged {
                let p = event.locationInWindow
                guard hypot(p.x - held.at.x, p.y - held.at.y) > Self.dragSlack else { return }
                self.held = nil
                onTileDrag?(held.tile.windowID)
                return
            }
            if event.type == .leftMouseUp {
                self.held = nil
                perfLog.notice("tile held for \(Int((event.timestamp - held.since) * 1000)) ms")
                held.tile.press()
                return
            }
        }
        super.sendEvent(event)
    }
}

/// Receives the sidebar's pointer events.
private final class PointerWatcher: NSResponder {
    var onEnter: (() -> Void)?
    var onMove: (() -> Void)?
    override func mouseEntered(with event: NSEvent) { onEnter?(); onMove?() }
    override func mouseMoved(with event: NSEvent) { onMove?() }
    override func mouseExited(with event: NSEvent) { onMove?() }
}

/// One tile: the picture of a window, or of a pair side by side as in the main area; app icons and title.
private final class TileView: NSView {
    /// One window's picture.
    @MainActor private final class Picture {
        let windowID: UInt32
        let layer = CALayer()
        /// The picture's size (pixels), to draw it aspect-fit with its own rounded corners.
        var contentSize: CGSize?
        var placeholder: CGImage?
        /// In the picture's top right corner; made for the first badge.
        var badge: BadgeView?
        /// In the top left corner while the pointer is on the picture.
        var close: TileButton?
        init(_ id: UInt32) {
            windowID = id
            layer.contentsGravity = .resizeAspect
            layer.cornerRadius = TileView.cornerRadius
            layer.masksToBounds = true
        }
    }

    let windowID: UInt32
    var onClick: ((UInt32) -> Void)?
    var onHover: ((UInt32) -> Void)?
    private var pictures: [Picture] = []
    /// Between a pair's two pictures while the pointer is on the tile.
    private var split: TileButton?
    /// How far the picture may grow on each side while the pointer is on the tile; 0 while it isn't.
    private var room: CGFloat = 0
    private var icons: [NSImageView] = []
    private let label = NSTextField(labelWithString: "")

    var isPair: Bool { pictures.count > 1 }

    init(windowID: UInt32) {
        self.windowID = windowID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = false
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    static let labelHeight: CGFloat = 16
    /// The thumbnail's corner radius; flights end on it.
    static let cornerRadius: CGFloat = 10
    /// Space between a badge or close button and its picture's edges.
    private static let badgeInset: CGFloat = 5
    /// How much larger the picture under the pointer is.
    private static let hoverGrowth = 0.06
    private static let hoverDuration = 0.15
    /// Space between a pair's two pictures.
    static let pairGap: CGFloat = 4

    func configure(_ m: TileModel) {
        label.stringValue = m.title
        if pictures.map(\.windowID) != m.parts.map(\.windowID) {
            pictures.forEach { $0.layer.removeFromSuperlayer(); $0.badge?.removeFromSuperview(); $0.close?.removeFromSuperview() }
            pictures = m.parts.map { Picture($0.windowID) }
            pictures.forEach { layer?.addSublayer($0.layer) }
        }
        for (picture, part) in zip(pictures, m.parts) {
            var rect = CGRect(x: 0, y: 0, width: 64, height: 64)
            picture.placeholder = part.icon?.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            setBadge(part.windowID, part.badge)
        }
        let images = m.parts.compactMap(\.icon)
        while icons.count > images.count { icons.removeLast().removeFromSuperview() }
        while icons.count < images.count {
            let v = NSImageView()
            v.imageScaling = .scaleProportionallyUpOrDown
            addSubview(v); icons.append(v)
        }
        for (view, image) in zip(icons, images) { view.image = image }
        for picture in pictures {
            picture.layer.borderWidth = m.isActive ? 3 : 0
            picture.layer.borderColor = NSColor.controlAccentColor.cgColor
        }
        toolTip = m.title
        needsLayout = true
    }

    /// Hides one window's picture, or (nil) all of them.
    func setPictureHidden(_ hidden: Bool, of id: UInt32? = nil) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for p in pictures where id == nil || p.windowID == id {
            p.layer.opacity = hidden ? 0 : 1
            p.badge?.alphaValue = hidden ? 0 : 1
            p.close?.alphaValue = hidden ? 0 : 1
        }
        if hidden { setRoom(0, animated: false) }   // the flying picture lands on the normal size
        CATransaction.commit()
    }

    func setBadge(_ id: UInt32, _ label: String?) {
        guard let p = pictures.first(where: { $0.windowID == id }), p.badge?.label != label else { return }
        guard let label else { p.badge?.removeFromSuperview(); p.badge = nil; return }
        let view = p.badge ?? {
            let v = BadgeView()
            v.wantsLayer = true
            v.layer?.zPosition = 1   // above the pictures
            v.alphaValue = CGFloat(p.layer.opacity)
            addSubview(v)
            p.badge = v
            return v
        }()
        view.label = label
        layoutPictures()
    }

    /// Shows the close button of the window at `point` (nil: of none), and a pair's split button;
    /// the one at `point` is highlighted. The picture grows, by at most `room` on each side.
    func hover(at point: NSPoint?, room: CGFloat, animated: Bool) {
        let isEmpty = pictures.contains { $0.layer.opacity == 0 }
        // Last, so new buttons are in place and grow along with the picture.
        defer { setRoom(point == nil || isEmpty ? 0 : room, animated: animated) }
        if point != nil, isPair, !isEmpty {
            if split == nil {
                let v = TileButton(.split)
                v.layer?.zPosition = 2
                addSubview(v)
                split = v
                layoutPictures()
            }
        } else { split?.removeFromSuperview(); split = nil }
        split?.isHighlighted = point.map { split?.frame.contains($0) ?? false } ?? false
        for p in pictures {
            let on = point.map { !isPair || area(of: p.windowID, in: bounds).contains($0) } ?? false
            guard on else { p.close?.removeFromSuperview(); p.close = nil; continue }
            let button = p.close ?? {
                let v = TileButton(.close)
                v.layer?.zPosition = 2   // above the pictures and badges
                v.alphaValue = CGFloat(p.layer.opacity)
                addSubview(v)
                p.close = v
                layoutPictures()
                return v
            }()
            button.isHighlighted = point.map(button.frame.contains) ?? false
        }
    }

    private func setRoom(_ new: CGFloat, animated: Bool) {
        guard new != room else { return }
        room = new
        layer?.zPosition = new > 0 ? 1 : 0   // above the neighbours if the tiles are close together
        guard animated else { layoutPictures(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.hoverDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            layoutPictures(animated: true)
        }
    }

    /// The tile's picture area, larger while the pointer is on it.
    func enlarged(_ whole: CGRect) -> CGRect { LayoutEngine.grown(whole, by: Self.hoverGrowth, room: room) }

    /// What the button at `point` does.
    func button(at point: NSPoint) -> TileAction? {
        if split?.frame.contains(point) == true { return .split(windowID) }
        return pictures.first { $0.close?.frame.contains(point) == true && $0.layer.opacity > 0 }.map { .close($0.windowID) }
    }

    /// The part of `whole` (the tile's picture area, in any coordinates) that shows window `id`.
    func area(of id: UInt32, in whole: CGRect) -> CGRect {
        guard isPair, let i = pictures.firstIndex(where: { $0.windowID == id }) else { return whole }
        let width = (whole.width - Self.pairGap) / 2
        return CGRect(x: i == 0 ? whole.minX : whole.maxX - width, y: whole.minY, width: width, height: whole.height)
    }

    /// The picture area above the title; each picture fills its aspect-fit rect, corners rounded
    /// on the picture itself (not on letterbox bars), exactly where a flight lands.
    private func layoutPictures(animated: Bool = false) {
        let whole = enlarged(CGRect(x: 0, y: Self.labelHeight + 2, width: bounds.width, height: max(0, bounds.height - Self.labelHeight - 2)))
        CATransaction.begin(); CATransaction.setDisableActions(!animated)
        if animated {   // as `setRoom`'s context, so the pictures and the views on them move as one
            CATransaction.setAnimationDuration(Self.hoverDuration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        }
        split?.frame = CGRect(x: (whole.midX - TileButton.side / 2).rounded(), y: (whole.midY - TileButton.side / 2).rounded(),
                              width: TileButton.side, height: TileButton.side)
        for p in pictures {
            let area = area(of: p.windowID, in: whole)
            p.layer.frame = p.contentSize.map { LayoutEngine.aspectFit($0, in: area) } ?? area
            p.close?.frame = CGRect(x: p.layer.frame.minX + Self.badgeInset, y: p.layer.frame.maxY - TileButton.side - Self.badgeInset,
                                    width: TileButton.side, height: TileButton.side)
            if let badge = p.badge {
                // Inside the corner: a badge reaching past it would be cut off at the sidebar's edge.
                let size = badge.size(maxWidth: p.layer.frame.width - 2 * Self.badgeInset)
                badge.frame = CGRect(x: p.layer.frame.maxX - size.width - Self.badgeInset,
                                     y: p.layer.frame.maxY - size.height - Self.badgeInset, width: size.width, height: size.height)
            }
        }
        CATransaction.commit()
    }

    /// `nil` (never captured, e.g. minimized before OneWindow started) shows the app icon instead.
    func setThumbnail(_ id: UInt32, _ contents: Any?) {
        guard let p = pictures.first(where: { $0.windowID == id }) else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        p.layer.contents = contents ?? p.placeholder
        p.layer.contentsGravity = contents == nil ? .center : .resize
        switch contents {
        case let image as CGImage: p.contentSize = CGSize(width: image.width, height: image.height)
        case let surface as IOSurface: p.contentSize = CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface))
        default: p.contentSize = nil
        }
        layoutPictures()
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        layoutPictures()
        var x: CGFloat = 0
        for icon in icons { icon.frame = NSRect(x: x, y: 0, width: 16, height: 16); x += 18 }
        if x > 0 { x += 2 }
        label.frame = NSRect(x: x, y: 0, width: max(0, bounds.width - x), height: Self.labelHeight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(windowID) }
    /// Called by the panel for every click on this tile, at the release (see `SidebarNSPanel`).
    func press() { onClick?(windowID) }
    /// Presses never reach here (the panel routes them); kept so none travels up the chain.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
