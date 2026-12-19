import AppKit

/// What a click on a tile's button does.
enum TileAction: Equatable { case close(UInt32), split(UInt32) }

/// A button on a sidebar tile: a white sign on a dark disc, coloured under the pointer. Only drawing:
/// the panel routes its clicks (see `SidebarNSPanel`).
final class TileButton: NSView {
    enum Kind { case close, split }
    static let side: CGFloat = 20

    private let kind: Kind

    var isHighlighted = false { didSet { if isHighlighted != oldValue { needsDisplay = true } } }

    init(_ kind: Kind) {
        self.kind = kind
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(kind == .close ? "Close" : "Split group")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let disc = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        (isHighlighted ? (kind == .close ? NSColor.systemRed : NSColor.controlAccentColor) : NSColor.black.withAlphaComponent(0.7)).setFill()
        disc.fill()
        NSColor.white.withAlphaComponent(0.35).setStroke()   // visible on dark pictures too
        disc.stroke()
        let sign = NSBezierPath()
        func line(_ points: NSPoint...) {
            sign.move(to: points[0])
            points.dropFirst().forEach { sign.line(to: $0) }
        }
        switch kind {
        case .close:
            let r = bounds.insetBy(dx: 6.5, dy: 6.5)
            line(NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.maxY))
            line(NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX, y: r.minY))
        case .split:   // two arrowheads pointing apart
            let c = NSPoint(x: bounds.midX, y: bounds.midY)
            for way in [-1.0, 1.0] {
                line(NSPoint(x: c.x + way * 2.2, y: c.y + 3), NSPoint(x: c.x + way * 5.2, y: c.y), NSPoint(x: c.x + way * 2.2, y: c.y - 3))
            }
        }
        sign.lineWidth = 1.8
        sign.lineCapStyle = .round
        sign.lineJoinStyle = .round
        NSColor.white.setStroke()
        sign.stroke()
    }
}
