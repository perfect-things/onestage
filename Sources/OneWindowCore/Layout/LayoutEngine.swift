import CoreGraphics

/// Pure geometry: where the sidebar, the content area, the active window and the sidebar
/// tiles go. All rects are in the AX / CoreGraphics global space (origin top-left of the
/// main display, y down), which is what AX positions use.
public struct Layout: Equatable, Sendable {
    /// The sidebar strip, or nil when the sidebar is hidden.
    public var sidebar: CGRect?
    /// The area a managed window is placed in (after margins and gap, before padding).
    public var content: CGRect
}

public enum LayoutEngine {
    /// - Parameter screen: the usable screen area (menu bar and Dock excluded), top-left origin.
    public static func layout(screen: CGRect, settings s: Settings) -> Layout {
        let m = s.contentMargins
        var content = CGRect(x: screen.minX + m.left, y: screen.minY + m.top,
                             width: screen.width - m.left - m.right,
                             height: screen.height - m.top - m.bottom)
        guard s.sidebarPosition != .hidden else { return Layout(sidebar: nil, content: content.nonNegative) }

        let maxThickness = (s.sidebarPosition.isVertical ? screen.width : screen.height) / 2
        let t = min(max(s.sidebarThickness, Settings.thicknessRange.lowerBound), Settings.thicknessRange.upperBound, maxThickness)
        let reserve = t + s.gap
        var sidebar: CGRect
        switch s.sidebarPosition {
        case .left:
            sidebar = CGRect(x: screen.minX, y: screen.minY, width: t, height: screen.height)
            content = content.insetBy(left: max(0, screen.minX + reserve - content.minX))
        case .right:
            sidebar = CGRect(x: screen.maxX - t, y: screen.minY, width: t, height: screen.height)
            content = content.insetBy(right: max(0, content.maxX - (screen.maxX - reserve)))
        case .top:
            sidebar = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: t)
            content = content.insetBy(top: max(0, screen.minY + reserve - content.minY))
        case .bottom:
            sidebar = CGRect(x: screen.minX, y: screen.maxY - t, width: screen.width, height: t)
            content = content.insetBy(bottom: max(0, content.maxY - (screen.maxY - reserve)))
        case .hidden:
            fatalError("handled above")
        }
        sidebar = sidebar.insetBy(dx: s.sidebarInset, dy: s.sidebarInset).nonNegative
        return Layout(sidebar: sidebar, content: content.nonNegative)
    }

    /// The frame for the active window inside `content`.
    /// A resizable window fills the padded area. A fixed-size one keeps its size and is centred;
    /// if it is larger than the area it is pinned to the area's top-left corner.
    public static func windowFrame(content: CGRect, padding p: Insets, windowSize: CGSize, resizable: Bool) -> CGRect {
        let clamp = { (v: Double) in min(max(v, 0), Settings.maxPadding) }
        let area = CGRect(x: content.minX + clamp(p.left), y: content.minY + clamp(p.top),
                          width: content.width - clamp(p.left) - clamp(p.right),
                          height: content.height - clamp(p.top) - clamp(p.bottom)).nonNegative
        if resizable { return area.integral }
        let x = area.minX + max(0, (area.width - windowSize.width) / 2)
        let y = area.minY + max(0, (area.height - windowSize.height) / 2)
        return CGRect(x: x, y: y, width: windowSize.width, height: windowSize.height).integral
    }

    /// Tile frames inside the sidebar, in the sidebar's own coordinate space (origin top-left).
    /// Tiles keep the content area's aspect ratio, fill the strip's cross axis, and are
    /// centred along the main axis when they all fit.
    /// - Returns: the tile rects and the total scrollable length along the main axis.
    public static func tiles(count: Int, sidebarSize: CGSize, vertical: Bool, spacing: Double, aspect: Double) -> (frames: [CGRect], length: Double) {
        guard count > 0, sidebarSize.width > 0, sidebarSize.height > 0 else { return ([], 0) }
        let aspect = aspect > 0 ? aspect : 16.0 / 10.0     // width / height
        let cross = vertical ? sidebarSize.width : sidebarSize.height
        let crossLen = max(0, cross - 2 * spacing)
        let tileW = vertical ? crossLen : crossLen * aspect
        let tileH = vertical ? crossLen / aspect : crossLen
        let step = (vertical ? tileH : tileW) + spacing
        let used = Double(count) * step + spacing
        let available = vertical ? sidebarSize.height : sidebarSize.width
        let lead = used < available ? (available - used) / 2 : 0
        let frames = (0..<count).map { i -> CGRect in
            let main = lead + spacing + Double(i) * step
            return vertical
                ? CGRect(x: spacing, y: main, width: tileW, height: tileH)
                : CGRect(x: main, y: spacing, width: tileW, height: tileH)
        }
        return (frames, max(used, available))
    }
}

extension CGRect {
    var nonNegative: CGRect { CGRect(x: minX, y: minY, width: max(0, width), height: max(0, height)) }
    func insetBy(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) -> CGRect {
        CGRect(x: minX + left, y: minY + top, width: width - left - right, height: height - top - bottom)
    }
}
