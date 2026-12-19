import AppKit
import SwiftUI

/// What a sidebar tile displays.
struct TileModel {
    let windowID: UInt32
    let title: String
    let icon: NSImage?
    let isActive: Bool
    /// "Minimized" / "Hidden": the tile is dimmed and the note shown after the title.
    let note: String?
}

/// The window strip: a borderless, non-activating, transparent panel with a scrollable column
/// (or row) of tiles.
@MainActor
final class SidebarPanel {
    var onClick: ((UInt32) -> Void)?
    var onHover: ((UInt32) -> Void)?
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
    private var vertical = true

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
        // A tracking area owned by a plain object: no extra view in the hierarchy.
        pointerWatcher.onEnter = { [weak self] in self?.onPointerEnter?() }
        scroll.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                             owner: pointerWatcher))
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
            view.setThumbnail(contents(model.windowID))
        }
    }

    func setThumbnail(_ id: UInt32, _ contents: Any?) { tiles[id]?.setThumbnail(contents) }

    /// Corner radius of a tile's picture; flights end on it.
    static var tileCornerRadius: CGFloat { TileView.cornerRadius }

    /// Window IDs in display order.
    var orderedIDs: [UInt32] { order }

    /// Hides a tile's picture (its title stays) while a picture is flying into it, so the
    /// flying picture becomes the tile's.
    func setTileHidden(_ id: UInt32, _ hidden: Bool) { tiles[id]?.setPictureHidden(hidden) }

    func revealAllTiles() { tiles.values.forEach { $0.setPictureHidden(false) } }

    var windowNumber: Int { panel.windowNumber }

    /// Every tile's on-screen frame in display order (diagnostics).
    var debugTileFrames: String {
        order.compactMap { id in tileFrame(id).map { "\(id)@y\(Int($0.minY))" } }.joined(separator: " ")
    }

    /// A tile's frame on screen, in AX coordinates (top-left origin), clipped to the visible
    /// part of the sidebar; nil if it has no tile or the sidebar is hidden.
    /// - Parameter fitting: the picture's size; the rect is then the aspect-fit rect the tile
    ///   draws that picture in, so a flying picture ends (or starts) exactly on the tile's own.
    func tileFrame(_ id: UInt32, fitting size: CGSize? = nil) -> CGRect? {
        guard panel.isVisible, let dest = destinations[id] else { return nil }
        // The picture part of the tile: everything above the title line (document is flipped).
        var picture = NSRect(x: dest.minX, y: dest.minY, width: dest.width, height: max(0, dest.height - TileView.labelHeight - 2))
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

    /// The strip reaches behind the menu bar; AppKit would push it below.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        // Hit-test against where tiles are going, not their views: a sliding tile's view still
        // reports its old frame, so the click would go to the tile that used to be there.
        if event.type == .leftMouseDown, let tile = tileAt?(event.locationInWindow) {
            tile.press()
            return
        }
        // A press on the sidebar's empty space is like a click on the desktop.
        if event.type == .leftMouseDown { onEmptyPress?(); return }
        super.sendEvent(event)
    }
}

/// Receives the sidebar's pointer-entered events.
private final class PointerWatcher: NSResponder {
    var onEnter: (() -> Void)?
    override func mouseEntered(with event: NSEvent) { onEnter?() }
}

/// One window tile: thumbnail, optional app icon, title, highlight when active.
private final class TileView: NSView {
    let windowID: UInt32
    var onClick: ((UInt32) -> Void)?
    var onHover: ((UInt32) -> Void)?
    private let thumb = CALayer()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init(windowID: UInt32) {
        self.windowID = windowID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = false
        thumb.contentsGravity = .resizeAspect
        thumb.cornerRadius = Self.cornerRadius
        thumb.masksToBounds = true
        thumb.backgroundColor = nil
        layer?.addSublayer(thumb)
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(label)
        addSubview(icon)
    }
    required init?(coder: NSCoder) { fatalError() }

    static let labelHeight: CGFloat = 16
    /// The thumbnail's corner radius; flights end on it.
    static let cornerRadius: CGFloat = 10
    /// The picture's size (pixels), to draw it aspect-fit with its own rounded corners.
    private var contentSize: CGSize?
    private var placeholder: CGImage?

    func configure(_ m: TileModel) {
        label.stringValue = m.note.map { "\(m.title) · \($0)" } ?? m.title
        var rect = CGRect(x: 0, y: 0, width: 64, height: 64)
        placeholder = m.icon?.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        icon.image = m.icon
        icon.isHidden = m.icon == nil
        layer?.borderWidth = m.isActive ? 3 : 0
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        toolTip = m.title
        needsLayout = true
    }

    /// `nil` (never captured, e.g. minimized before OneWindow started) shows the app icon instead.
    func setPictureHidden(_ hidden: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        thumb.opacity = hidden ? 0 : 1
        CATransaction.commit()
    }

    /// The thumbnail's rect in the tile's coordinates.
    var thumbnailRect: NSRect { thumb.frame }

    /// The picture area above the title; the picture fills its aspect-fit rect, corners rounded
    /// on the picture itself (not on letterbox bars), exactly where a flight lands.
    private func layoutThumb() {
        let area = CGRect(x: 0, y: Self.labelHeight + 2, width: bounds.width, height: max(0, bounds.height - Self.labelHeight - 2))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        thumb.frame = contentSize.map { LayoutEngine.aspectFit($0, in: area) } ?? area
        CATransaction.commit()
    }

    func setThumbnail(_ contents: Any?) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        thumb.contents = contents ?? placeholder
        thumb.contentsGravity = contents == nil ? .center : .resize
        switch contents {
        case let image as CGImage: contentSize = CGSize(width: image.width, height: image.height)
        case let surface as IOSurface: contentSize = CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface))
        default: contentSize = nil
        }
        layoutThumb()
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let labelH = Self.labelHeight
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layoutThumb()
        CATransaction.commit()
        let iconSide: CGFloat = icon.isHidden ? 0 : 16
        icon.frame = NSRect(x: 0, y: 0, width: iconSide, height: iconSide)
        label.frame = NSRect(x: iconSide + (iconSide > 0 ? 4 : 0), y: 0, width: bounds.width - iconSide - 4, height: labelH)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(windowID) }
    /// Called by the panel for every press on this tile (see `SidebarNSPanel`).
    func press() { onClick?(windowID) }
    /// Presses never reach here (the panel routes them); kept so none travels up the chain.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // TODO: drag & drop reordering (manual order) — WindowSorting.move does the bookkeeping.
}
