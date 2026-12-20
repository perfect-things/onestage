import CoreGraphics

/// Pure geometry: where the sidebar, the content area, the active window and the sidebar
/// tiles go. All rects are in the AX / CoreGraphics global space (origin top-left of the
/// main display, y down), which is what AX positions use.
public struct Layout: Equatable, Sendable {
    /// The sidebar strip along its screen edge, or nil when the sidebar is hidden.
    public var sidebar: CGRect?
    /// The area the active window is placed in (the screen minus the sidebar, minus the margins).
    public var content: CGRect
    /// How far the sidebar reaches behind the menu bar (top) and a Dock at the bottom: room kept
    /// free at the strip's ends, so the first and last tiles can be scrolled clear of them.
    public var covered = Insets()
}

public enum LayoutEngine {
    /// - Parameter screen: the usable screen area (menu bar and Dock excluded), top-left origin.
    /// - Parameter display: the whole display. A left or right sidebar spans its full height,
    ///   behind the menu bar and the Dock; nil keeps the sidebar within the usable area.
    public static func layout(screen: CGRect, display: CGRect? = nil, settings s: Settings) -> Layout {
        var rest = screen
        var sidebar: CGRect?
        var covered = Insets()
        if let display, s.sidebarPosition.isVertical {
            covered = Insets(top: max(0, screen.minY - display.minY), bottom: max(0, display.maxY - screen.maxY))
        }
        if s.sidebarPosition != .hidden {
            let range = Settings.sidebarThicknessRange
            // Never more than half of a small screen.
            let t = min(min(max(s.sidebarThickness, range.lowerBound), range.upperBound),
                        (s.sidebarPosition.isVertical ? screen.width : screen.height) / 2).rounded()
            switch s.sidebarPosition {
            case .left:
                sidebar = CGRect(x: screen.minX, y: screen.minY - covered.top, width: t, height: screen.height + covered.top + covered.bottom)
                rest = rest.insetBy(left: t)
            case .right:
                sidebar = CGRect(x: screen.maxX - t, y: screen.minY - covered.top, width: t, height: screen.height + covered.top + covered.bottom)
                rest = rest.insetBy(right: t)
            case .top:
                sidebar = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: t)
                rest = rest.insetBy(top: t)
            case .bottom:
                sidebar = CGRect(x: screen.minX, y: screen.maxY - t, width: screen.width, height: t)
                rest = rest.insetBy(bottom: t)
            case .hidden:
                break
            }
        }
        let m = s.mainMargins.clamped(to: Settings.spacingRange)
        let content = rest.insetBy(top: m.top, left: m.left, bottom: m.bottom, right: m.right).nonNegative
        return Layout(sidebar: sidebar, content: content, covered: covered)
    }

    /// One half of `content`, for a window of a pair, with `gap` between the halves.
    public static func half(of content: CGRect, _ side: Side, gap: Double) -> CGRect {
        let gap = min(max(gap, Settings.spacingRange.lowerBound), Settings.spacingRange.upperBound)
        let width = max(0, ((content.width - gap) / 2).rounded(.down))
        return CGRect(x: side == .left ? content.minX : content.maxX - width, y: content.minY, width: width, height: content.height)
    }

    /// The frame for the active window inside `content`.
    /// A resizable window fills it. A fixed-size one keeps its size and is centred;
    /// if it is larger than the area it is pinned to the area's top-left corner.
    public static func windowFrame(content: CGRect, windowSize: CGSize, resizable: Bool) -> CGRect {
        if resizable { return content.integral }
        let x = content.minX + max(0, (content.width - windowSize.width) / 2)
        let y = content.minY + max(0, (content.height - windowSize.height) / 2)
        return CGRect(x: x, y: y, width: windowSize.width, height: windowSize.height).integral
    }

    /// `frame` moved, and shrunk if it must be, just enough to lie inside `content`; a frame
    /// already inside is returned as it is. A fixed-size window keeps its size (pinned to the
    /// area's top-left corner if it is larger).
    public static func fit(_ frame: CGRect, into content: CGRect, resizable: Bool) -> CGRect {
        var size = frame.size
        if resizable { size = CGSize(width: min(size.width, content.width), height: min(size.height, content.height)) }
        let x = max(content.minX, min(frame.minX, content.maxX - size.width))
        let y = max(content.minY, min(frame.minY, content.maxY - size.height))
        return CGRect(x: x, y: y, width: size.width, height: size.height).integral
    }

    /// Tile frames inside the sidebar, in the sidebar's own coordinate space (origin top-left).
    ///
    /// Tiles sit inside `padding`, fill the cross axis, keep the content area's aspect ratio for
    /// their picture (plus `labelHeight` for the title line under it), are `gap` apart (gaps only
    /// between tiles), and are centred along the main axis when they all fit.
    /// - Parameter covered: extra room outside the padding (see `Layout.covered`); not clamped
    ///   like the padding, since the Dock can be taller.
    /// - Returns: the tile rects and the total scrollable length along the main axis.
    public static func tiles(count: Int, sidebarSize: CGSize, vertical: Bool, padding: Insets, gap: Double,
                             aspect: Double, labelHeight: Double = 0, covered: Insets = Insets()) -> (frames: [CGRect], length: Double) {
        guard count > 0, sidebarSize.width > 0, sidebarSize.height > 0 else { return ([], 0) }
        let p = padding.clamped(to: Settings.spacingRange)
        let gap = min(max(gap, Settings.spacingRange.lowerBound), Settings.spacingRange.upperBound)
        let aspect = aspect > 0 ? aspect : 16.0 / 10.0     // picture width / height
        let tileW: Double, tileH: Double
        if vertical {
            tileW = max(0, sidebarSize.width - p.left - p.right)
            tileH = tileW / aspect + labelHeight
        } else {
            tileH = max(0, sidebarSize.height - p.top - p.bottom)
            tileW = max(0, tileH - labelHeight) * aspect
        }
        let tileLen = vertical ? tileH : tileW
        let leadPad = vertical ? p.top + covered.top : p.left + covered.left
        let trailPad = vertical ? p.bottom + covered.bottom : p.right + covered.right
        let available = (vertical ? sidebarSize.height : sidebarSize.width) - leadPad - trailPad
        let used = Double(count) * tileLen + Double(count - 1) * gap
        let lead = leadPad + max(0, (available - used) / 2)
        let frames = (0..<count).map { i -> CGRect in
            let main = lead + Double(i) * (tileLen + gap)
            return vertical
                ? CGRect(x: p.left, y: main, width: tileW, height: tileH)
                : CGRect(x: main, y: p.top, width: tileW, height: tileH)
        }
        return (frames, max(used + leadPad + trailPad, vertical ? sidebarSize.height : sidebarSize.width))
    }
}

extension LayoutEngine {
    /// The largest rect of `size`'s aspect ratio centred in `rect` (aspect fit).
    public static func aspectFit(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, rect.width > 0, rect.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    /// `rect` grown around its centre, in proportion, by at most `room` on any side.
    public static func grown(_ rect: CGRect, by share: Double, room: Double) -> CGRect {
        let longest = max(rect.width, rect.height)
        guard longest > 0 else { return rect }
        let share = min(share, 2 * max(0, room) / longest)
        return rect.insetBy(dx: -rect.width * share / 2, dy: -rect.height * share / 2)
    }
}

extension CGRect {
    var nonNegative: CGRect { CGRect(x: minX, y: minY, width: max(0, width), height: max(0, height)) }
    func insetBy(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) -> CGRect {
        CGRect(x: minX + left, y: minY + top, width: width - left - right, height: height - top - bottom)
    }
}
