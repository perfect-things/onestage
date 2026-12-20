import CoreGraphics

/// Which AX windows become sidebar entries. Pure, so it is unit-tested.
///
/// Rules follow Wicher's (`~/Projects/wicher`, `WindowEnumerator.scanApp` / `WindowAssembly`):
/// - every app except `.prohibited` ones is scanned, so menu-bar apps' Settings windows count;
/// - only standard windows: dialogs, sheets, floating panels, popovers and system dialogs are not
///   windows you switch to. A missing subrole needs the plausible-size floor: Finder's rename field
///   (its field editor, about 80×18) is a window of its own with no subrole, and took over the main
///   area whenever a file was renamed;
/// - nothing smaller than `minWindowSize` is a window you switch to, whatever its subrole;
/// - minimized windows and windows of hidden apps are kept. While its app is hidden, AppKit reports
///   a normal window's subrole as `AXDialog` (seen on 27.3), so for hidden apps the subrole is
///   ignored and Wicher's plausible-size floor (200×120) is used instead. A minimized Finder window
///   reports `AXDialog` too, so minimized dialogs get the same floor;
/// - for agent (menu-bar) apps, which own many scratch and HUD windows, the window must also be
///   plausibly sized and actually shown (on screen, or minimized).
public enum WindowFilter {
    public struct Candidate: Sendable {
        public var subrole: String?
        public var minimized: Bool
        public var appIsRegular: Bool
        public var appHidden: Bool
        /// In the window server's on-screen list (current Space, not minimized, app not hidden).
        public var onScreen: Bool
        public var size: CGSize?
        /// Layer of the window in CGWindowList, if known. Full-screen Spaces add non-zero-layer shims.
        public var layer: Int?

        public init(subrole: String?, minimized: Bool, appIsRegular: Bool, appHidden: Bool,
                    onScreen: Bool, size: CGSize?, layer: Int? = 0) {
            self.subrole = subrole; self.minimized = minimized; self.appIsRegular = appIsRegular
            self.appHidden = appHidden; self.onScreen = onScreen; self.size = size; self.layer = layer
        }
    }

    public static let standardSubrole = "AXStandardWindow"
    /// Smallest size an agent app's window must have to count (rejects HUDs and icon caches).
    public static let minAgentSize = CGSize(width: 160, height: 100)

    /// Below this a window is a field editor, tooltip or badge, never one you switch to.
    public static let minWindowSize = CGSize(width: 100, height: 50)

    /// Wicher's `isPlausibleWindow` floor, for windows whose subrole can't be trusted.
    public static let minPlausibleSize = CGSize(width: 200, height: 120)

    /// Smallest floating window taken for a picture-in-picture video; smaller ones are tooltips and badges.
    public static let minPictureInPictureSize = CGSize(width: 160, height: 90)

    /// Whether an on-screen window looks like a picture-in-picture video: visible, floating above
    /// normal windows, and big enough. Its title would say so, but is translated.
    public static func isPictureInPicture(layer: Int, size: CGSize, alpha: Double) -> Bool {
        layer == Int(CGWindowLevelForKey(.floatingWindow)) && alpha > 0
            && size.width >= minPictureInPictureSize.width && size.height >= minPictureInPictureSize.height
    }

    /// Whether a window the window server knows is open on a Space that isn't showing, where AX can't
    /// see it. `spaces` is empty for a closed window its app keeps; nil (unknown) counts as open.
    public static func isOpenElsewhere(layer: Int, size: CGSize, spaces: Set<UInt64>?, current: Set<UInt64>?) -> Bool {
        guard layer == 0, isPlausible(size) else { return false }
        guard let spaces, let current else { return true }
        return !spaces.isEmpty && spaces.isDisjoint(with: current)
    }

    public static func isPlausible(_ size: CGSize) -> Bool {
        size.width >= minPlausibleSize.width && size.height >= minPlausibleSize.height
    }

    public static func accepts(_ c: Candidate) -> Bool {
        if let layer = c.layer, layer != 0 { return false }
        if c.appHidden || (c.minimized && c.subrole == "AXDialog") {
            guard let s = c.size else { return false }
            return isPlausible(s)
        }
        if let s = c.size, s.width < minWindowSize.width || s.height < minWindowSize.height { return false }
        guard let subrole = c.subrole else { return c.size.map(isPlausible) ?? false }
        if subrole != standardSubrole { return false }
        if c.appIsRegular { return true }
        // Agent apps: must be plausibly sized and shown. A window they closed but keep alive is
        // neither on screen nor minimized.
        if let s = c.size, s.width < minAgentSize.width || s.height < minAgentSize.height { return false }
        return c.onScreen || c.minimized || c.appHidden
    }
}
