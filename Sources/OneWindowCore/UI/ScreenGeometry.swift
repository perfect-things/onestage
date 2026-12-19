import AppKit

/// Converts between AppKit screen coordinates (origin bottom-left of the primary display, y up)
/// and AX/CoreGraphics coordinates (origin top-left of the primary display, y down).
@MainActor
enum ScreenGeometry {
    /// v1 manages the primary display only (the one with the menu bar).
    static var primary: NSScreen? { NSScreen.screens.first }
    private static var primaryHeight: CGFloat { primary?.frame.height ?? 0 }

    /// The primary display's usable area (menu bar and Dock excluded), in AX coordinates.
    static var usableArea: CGRect {
        guard let s = primary else { return .zero }
        return toAX(s.visibleFrame)
    }

    /// The whole primary display (menu bar and Dock included), in AX coordinates.
    static var displayArea: CGRect { primary.map { toAX($0.frame) } ?? .zero }

    static func toAX(_ r: NSRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    static func toAppKit(_ r: CGRect) -> NSRect {
        NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
}
