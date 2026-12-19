import AppKit

/// The close button on a sidebar tile: a white cross on a dark disc, red under the pointer. Only
/// drawing: the panel routes its clicks (see `SidebarNSPanel`).
final class CloseButton: NSView {
    static let side: CGFloat = 20

    var isHighlighted = false { didSet { if isHighlighted != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Close")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let disc = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        (isHighlighted ? NSColor.systemRed : NSColor.black.withAlphaComponent(0.7)).setFill()
        disc.fill()
        NSColor.white.withAlphaComponent(0.35).setStroke()   // visible on dark pictures too
        disc.stroke()
        let r = bounds.insetBy(dx: 6.5, dy: 6.5), cross = NSBezierPath()
        cross.move(to: NSPoint(x: r.minX, y: r.minY)); cross.line(to: NSPoint(x: r.maxX, y: r.maxY))
        cross.move(to: NSPoint(x: r.minX, y: r.maxY)); cross.line(to: NSPoint(x: r.maxX, y: r.minY))
        cross.lineWidth = 1.8
        cross.lineCapStyle = .round
        NSColor.white.setStroke()
        cross.stroke()
    }
}
