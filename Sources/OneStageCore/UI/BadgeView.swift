import AppKit

/// A Dock-style badge: white text on a red capsule, or a small red dot for an empty label.
final class BadgeView: NSView {
    static let height: CGFloat = 20
    private static let dot: CGFloat = 12
    private static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)

    var label = "" { didSet { if label != oldValue { needsDisplay = true } } }

    private var text: NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: label, attributes: [.font: Self.font, .foregroundColor: NSColor.white, .paragraphStyle: style])
    }

    /// A circle for a short label, a capsule no wider than `maxWidth` for a long one.
    func size(maxWidth: CGFloat) -> CGSize {
        if label.isEmpty { return CGSize(width: Self.dot, height: Self.dot) }
        return CGSize(width: max(Self.height, min(maxWidth, (text.size().width + 12).rounded(.up))), height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        guard !label.isEmpty else { return }
        let text = text, height = text.size().height
        text.draw(in: NSRect(x: 4, y: (bounds.height - height) / 2, width: bounds.width - 8, height: height))
    }
}
