import CoreGraphics
import Foundation

/// Edge insets in points, independent of AppKit/SwiftUI so the layout engine stays pure.
public struct Insets: Codable, Equatable, Sendable {
    public var top: Double, left: Double, bottom: Double, right: Double
    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top; self.left = left; self.bottom = bottom; self.right = right
    }
    public static func all(_ v: Double) -> Insets { Insets(top: v, left: v, bottom: v, right: v) }

    /// Each edge clamped to `range`.
    public func clamped(to range: ClosedRange<Double>) -> Insets {
        func c(_ v: Double) -> Double { min(max(v, range.lowerBound), range.upperBound) }
        return Insets(top: c(top), left: c(left), bottom: c(bottom), right: c(right))
    }
}

public enum SidebarPosition: String, Codable, CaseIterable, Sendable {
    case left, right, top, bottom, hidden
    public var isVertical: Bool { self == .left || self == .right }
}

public enum WindowOrdering: String, Codable, CaseIterable, Sendable {
    /// Like Apple's Stage Manager: the window you leave takes the slot of the one you clicked,
    /// so no other tile moves; new windows go to the top.
    case stageManager
    case recent
    /// The user's own order, made by dragging tiles (`ManualOrder`).
    case manual
}

public enum AnimationSpeed: String, Codable, CaseIterable, Sendable {
    case slow, normal, fast, off

    /// Speed of the swap animation's spring relative to Apple's (1); 0 means no animation.
    public var speed: Double {
        switch self { case .off: 0; case .fast: 1.6; case .normal: 1; case .slow: 0.6 }
    }

    /// Roughly how long the motion lasts, in seconds (0 when off).
    public var duration: Double { speed > 0 ? 0.45 / speed : 0 }
}

/// Every user-configurable option. Persisted as one JSON blob in UserDefaults.
public struct Settings: Codable, Equatable, Sendable {
    // General
    public var animationSpeed: AnimationSpeed = .normal
    public var showMenuBarIcon: Bool = true

    // Sidebar
    public var sidebarPosition: SidebarPosition = .left
    /// The sidebar's width (left/right) or height (top/bottom) in points.
    public var sidebarThickness: Double = 200
    /// Space between the sidebar's edges and its tiles.
    public var sidebarPadding: Insets = .all(12)
    /// Space between neighbouring tiles (not around them).
    public var tileGap: Double = 12
    public var ordering: WindowOrdering = .stageManager
    /// The active window (or pair) keeps its tile, outlined. Off: it has none, as in Stage Manager.
    public var showActiveInSidebar: Bool = false
    public var showAppIcons: Bool = true
    public var showBadges: Bool = true
    /// A tile's close button quits the app when it closes its last window.
    public var quitAppWithLastWindow: Bool = false

    // Main window
    /// Space around the active window. The margin on the sidebar's side is also the gap to it.
    public var mainMargins: Insets = .all(8)
    /// On: the active window fills the main area and is put back after every move or resize.
    /// Off: it keeps its own frame and is only moved or shrunk into the main area when
    /// OneStage places it (like eugene-tea/stage-manager); the user's own moves are left alone.
    public var keepMainWindowMaximised: Bool = true
    /// When the active window is closed, minimized or hidden, the most recently used one takes its
    /// place (as in Stage Manager). Off: the main area stays empty.
    public var switchToRecentWindow: Bool = false
    /// Space between the two windows of a group.
    public var groupGap: Double = 8
    /// Global shortcuts by command name (`CommandRegistry`). Only assigned ones are listed.
    public var shortcuts: [String: HotKeyCombo] = Settings.defaultShortcuts
    /// Commands whose default shortcut has been given already, so one the user removed stays removed
    /// and a default added in a later version still arrives.
    public var shortcutDefaultsGiven: Set<String> = Set(Settings.defaultShortcuts.keys)

    public static let defaultShortcuts: [String: HotKeyCombo] = ["fullSize": .fullSizeDefault, "palette": .paletteDefault]

    public init() {}

    /// Ranges the Settings UI offers; the layout engine clamps to them too.
    public static let sidebarThicknessRange: ClosedRange<Double> = 100...600
    public static let spacingRange: ClosedRange<Double> = 0...100

    /// The sidebar's width used to be a share of the screen's.
    /// The full-size toggle had its own setting before every command could have a shortcut.
    private enum OldKeys: String, CodingKey { case sidebarSize, fullSizeShortcut }

    static func thickness(share: Double, of length: Double) -> Double {
        min(max((share * length / 10).rounded() * 10, sidebarThicknessRange.lowerBound), sidebarThicknessRange.upperBound)
    }

    // Decode field by field so adding a setting never resets the user's other settings, and a
    // removed or renamed one is simply ignored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings.init()
        animationSpeed = (try? c.decode(AnimationSpeed.self, forKey: .animationSpeed)) ?? d.animationSpeed
        showMenuBarIcon = (try? c.decode(Bool.self, forKey: .showMenuBarIcon)) ?? d.showMenuBarIcon
        sidebarPosition = (try? c.decode(SidebarPosition.self, forKey: .sidebarPosition)) ?? d.sidebarPosition
        if let points = try? c.decode(Double.self, forKey: .sidebarThickness) {
            sidebarThickness = points
        } else if let share = try? decoder.container(keyedBy: OldKeys.self).decode(Double.self, forKey: .sidebarSize) {
            let display = CGDisplayBounds(CGMainDisplayID())
            sidebarThickness = Self.thickness(share: share, of: sidebarPosition.isVertical ? display.width : display.height)
        }
        sidebarPadding = (try? c.decode(Insets.self, forKey: .sidebarPadding)) ?? d.sidebarPadding
        tileGap = (try? c.decode(Double.self, forKey: .tileGap)) ?? d.tileGap
        ordering = (try? c.decode(WindowOrdering.self, forKey: .ordering)) ?? d.ordering
        showActiveInSidebar = (try? c.decode(Bool.self, forKey: .showActiveInSidebar)) ?? d.showActiveInSidebar
        showAppIcons = (try? c.decode(Bool.self, forKey: .showAppIcons)) ?? d.showAppIcons
        showBadges = (try? c.decode(Bool.self, forKey: .showBadges)) ?? d.showBadges
        quitAppWithLastWindow = (try? c.decode(Bool.self, forKey: .quitAppWithLastWindow)) ?? d.quitAppWithLastWindow
        mainMargins = (try? c.decode(Insets.self, forKey: .mainMargins)) ?? d.mainMargins
        keepMainWindowMaximised = (try? c.decode(Bool.self, forKey: .keepMainWindowMaximised)) ?? d.keepMainWindowMaximised
        switchToRecentWindow = (try? c.decode(Bool.self, forKey: .switchToRecentWindow)) ?? d.switchToRecentWindow
        groupGap = (try? c.decode(Double.self, forKey: .groupGap)) ?? d.groupGap
        var given = (try? c.decode(Set<String>.self, forKey: .shortcutDefaultsGiven)) ?? []
        if let saved = try? c.decode([String: HotKeyCombo].self, forKey: .shortcuts) {
            shortcuts = saved
            given.formUnion(saved.keys)
            if given.isEmpty { given = ["fullSize"] }   // saved before this was kept: full size's came with them
        } else if let old = try? decoder.container(keyedBy: OldKeys.self).decode(HotKeyCombo.self, forKey: .fullSizeShortcut) {
            shortcuts = ["fullSize": old]
            given = ["fullSize"]
        } else {
            given = []
            shortcuts = [:]
        }
        for (name, combo) in Self.defaultShortcuts where !given.contains(name) && !shortcuts.values.contains(combo) {
            shortcuts[name] = combo
        }
        shortcutDefaultsGiven = given.union(Self.defaultShortcuts.keys)
    }
}

/// Loads and saves `Settings`; observable so SwiftUI and the window manager react to changes.
@MainActor
@Observable
public final class SettingsStore {
    public static let defaultsKey = "settings.v1"
    private let defaults: UserDefaults

    public var settings: Settings {
        didSet { if settings != oldValue { save(); onChange?(settings) } }
    }
    /// Called after every change (the window manager re-lays out, the menu bar icon updates).
    @ObservationIgnored public var onChange: ((Settings) -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let s = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = s
        } else {
            settings = Settings()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
