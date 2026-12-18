import AppKit

/// What a sidebar tile displays.
struct TileModel {
    let windowID: UInt32
    let title: String
    let icon: NSImage?
    let isActive: Bool
    /// "Minimized" / "Hidden": the tile is dimmed and the note shown after the title.
    let note: String?
}

/// The window strip: a borderless, non-activating glass panel with a scrollable column (or row) of tiles.
@MainActor
final class SidebarPanel {
    var onClick: ((UInt32) -> Void)?
    var onHover: ((UInt32) -> Void)?
    /// Called when the set of tiles visible in the scroll view may have changed (scroll, relayout).
    var onVisibleTilesChange: (() -> Void)?

    private let panel: NSPanel
    private let glass = NSGlassEffectView()
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private var tiles: [UInt32: TileView] = [:]
    private var order: [UInt32] = []
    private var vertical = true

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        panel.isMovable = false

        glass.cornerRadius = 22
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onVisibleTilesChange?() }
        }
        glass.contentView = scroll
        panel.contentView = glass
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
    func update(_ models: [TileModel], spacing: Double, aspect: Double, contents: (UInt32) -> Any?) {
        let ids = models.map(\.windowID)
        for (id, view) in tiles where !ids.contains(id) { view.removeFromSuperview(); tiles[id] = nil }
        order = ids
        let size = scroll.contentSize
        let (frames, length) = LayoutEngine.tiles(count: models.count, sidebarSize: size, vertical: vertical, spacing: spacing, aspect: aspect)
        document.frame = vertical ? NSRect(x: 0, y: 0, width: size.width, height: length)
                                  : NSRect(x: 0, y: 0, width: length, height: size.height)
        for (model, frame) in zip(models, frames) {
            let view = tiles[model.windowID] ?? {
                let v = TileView(windowID: model.windowID)
                v.onClick = { [weak self] id in self?.onClick?(id) }
                v.onHover = { [weak self] id in self?.onHover?(id) }
                document.addSubview(v)
                tiles[model.windowID] = v
                return v
            }()
            view.frame = frame
            view.configure(model)
            view.setThumbnail(contents(model.windowID))
        }
        onVisibleTilesChange?()
    }

    func setThumbnail(_ id: UInt32, _ contents: Any?) { tiles[id]?.setThumbnail(contents) }

    /// Window IDs of tiles at least partly inside the visible scroll area.
    var visibleWindowIDs: Set<UInt32> {
        let visible = scroll.contentView.bounds
        return Set(tiles.filter { $0.value.frame.intersects(visible) }.map(\.key))
    }

    var windowNumber: Int { panel.windowNumber }
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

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
        thumb.cornerRadius = 10
        thumb.masksToBounds = true
        thumb.backgroundColor = NSColor.black.withAlphaComponent(0.15).cgColor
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

    private var placeholder: CGImage?

    func configure(_ m: TileModel) {
        label.stringValue = m.note.map { "\(m.title) · \($0)" } ?? m.title
        thumb.opacity = m.note == nil ? 1 : 0.55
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
    func setThumbnail(_ contents: Any?) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        thumb.contents = contents ?? placeholder
        thumb.contentsGravity = contents == nil ? .center : .resizeAspect
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let labelH: CGFloat = 16
        CATransaction.begin(); CATransaction.setDisableActions(true)
        thumb.frame = CGRect(x: 0, y: labelH + 2, width: bounds.width, height: max(0, bounds.height - labelH - 2))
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
    override func mouseUp(with event: NSEvent) { onClick?(windowID) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // TODO: drag & drop reordering (manual order) — WindowSorting.move does the bookkeeping.
}
