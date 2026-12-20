import AppKit

/// Whether a screen point (AppKit coordinates) is on the bare desktop: the topmost window there
/// is Finder's desktop, below every normal window, and the point isn't on an icon.
@MainActor enum DesktopHit {
    static func isDesktop(at point: NSPoint) -> Bool {
        let ax = ScreenGeometry.toAX(CGRect(origin: point, size: .zero)).origin
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        for info in list {
            guard let b = info[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b),
                  r.contains(ax), (info[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            // The Dock keeps a transparent full-screen window above everything: not a target.
            if layer > 0, let screen = ScreenGeometry.primary, r.size == screen.frame.size { continue }
            return layer < 0 && (info[kCGWindowOwnerName as String] as? String) == "Finder" && isWallpaper(ax)
        }
        return false
    }

    /// The bare wallpaper, from AX: Finder's desktop group (subrole AXDesktop). Desktop icons
    /// (their image and label) and Dock icons, which the Dock's full-screen window hides from the
    /// window list above, are other elements.
    private static func isWallpaper(_ ax: CGPoint) -> Bool {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(ax.x), Float(ax.y), &element) == .success,
              let element else { return false }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        return subrole as? String == "AXDesktop"
    }
}
