import AppKit

/// What is drawn while a window is dragged between the sidebar and the main area: its picture
/// under the pointer, and the outline of the place it would land in. Two click-through panels,
/// apart from `SwitchAnimator`'s, whose pictures come and go on their own.
@MainActor
final class DragOverlay {
    private let picturePanel = ClickThroughPanel(), outlinePanel = ClickThroughPanel()
    private let picture = CALayer(), image = CALayer(), outline = CALayer()

    init() {
        picturePanel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        picture.shadowColor = NSColor.black.cgColor
        picture.shadowOpacity = 0.4
        picture.shadowRadius = 14
        picture.shadowOffset = CGSize(width: 0, height: -6)
        image.cornerRadius = SidebarPanel.tileCornerRadius
        image.masksToBounds = true
        image.contentsGravity = .resize
        picture.addSublayer(image)
        picturePanel.contentView?.layer?.addSublayer(picture)
        outline.cornerRadius = 12
        outline.borderWidth = 2
        outlinePanel.contentView?.layer?.addSublayer(outline)
    }

    /// Shows the dragged window's picture; `frame` is in AX coordinates.
    func showPicture(_ content: CGImage?, at frame: CGRect) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        image.contents = content
        image.backgroundColor = content == nil ? NSColor.windowBackgroundColor.cgColor : nil
        CATransaction.commit()
        movePicture(to: frame)
        picturePanel.orderFrontRegardless()
    }

    func movePicture(to frame: CGRect) {
        guard let local = picturePanel.cover(frame) else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        picture.frame = local
        image.frame = picture.bounds
        CATransaction.commit()
    }

    func hidePicture() { picturePanel.orderOut(nil) }

    /// Outlines `frame` (AX coordinates); nil removes the outline.
    /// - Parameter window: the window to draw it directly behind; nil draws it above the windows.
    func outline(_ frame: CGRect?, behind window: UInt32? = nil, animated: Bool) {
        guard let frame, let local = outlinePanel.cover(frame) else { outlinePanel.orderOut(nil); return }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || !outlinePanel.isVisible)
        CATransaction.setAnimationDuration(0.2)
        outline.frame = local
        outline.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor
        outline.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        CATransaction.commit()
        if let window {
            outlinePanel.level = .normal
            outlinePanel.order(.below, relativeTo: Int(window))
        } else {
            outlinePanel.level = .floating
            outlinePanel.orderFrontRegardless()
        }
    }

    func clear() { hidePicture(); outline(nil, animated: false) }
}

/// A transparent panel over the whole primary display that lets every click through.
private final class ClickThroughPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        let view = NSView()
        view.wantsLayer = true
        contentView = view
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Covers the display and converts `ax` into the content layer's space (bottom-left origin).
    func cover(_ ax: CGRect) -> CGRect? {
        guard let screen = ScreenGeometry.primary else { return nil }
        if frame != screen.frame { setFrame(screen.frame, display: false) }
        return ScreenGeometry.toAppKit(ax).offsetBy(dx: -frame.minX, dy: -frame.minY)
    }
}
