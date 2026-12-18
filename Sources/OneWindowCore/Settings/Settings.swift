import Foundation

/// Edge insets in points, independent of AppKit/SwiftUI so the layout engine stays pure.
public struct Insets: Codable, Equatable, Sendable {
    public var top: Double, left: Double, bottom: Double, right: Double
    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top; self.left = left; self.bottom = bottom; self.right = right
    }
    public static func all(_ v: Double) -> Insets { Insets(top: v, left: v, bottom: v, right: v) }
}

public enum SidebarPosition: String, Codable, CaseIterable, Sendable {
    case left, right, top, bottom, hidden
    public var isVertical: Bool { self == .left || self == .right }
}

public enum WindowOrdering: String, Codable, CaseIterable, Sendable {
    case recent, alphabetical, manual
}

public enum AnimationSpeed: String, Codable, CaseIterable, Sendable {
    case off, fast, normal, slow
    /// Duration of the swap animation in seconds; 0 means no animation.
    public var duration: Double {
        switch self { case .off: 0; case .fast: 0.18; case .normal: 0.3; case .slow: 0.6 }
    }
}

/// How sidebar thumbnails are refreshed.
public enum ThumbnailMode: String, Codable, CaseIterable, Sendable {
    /// Keep the thumbnail taken when the window was last active; refresh once on hover. ~0% CPU at rest.
    case hoverRefresh
    /// Live, about 2 frames per second, visible tiles only.
    case liveLow
    /// Live, about 10 frames per second, visible tiles only.
    case liveSmooth

    public var liveFPS: Int? {
        switch self { case .hoverRefresh: nil; case .liveLow: 2; case .liveSmooth: 10 }
    }
}

/// Every user-configurable option. Persisted as one JSON blob in UserDefaults.
public struct Settings: Codable, Equatable, Sendable {
    // Sidebar
    public var sidebarPosition: SidebarPosition = .left
    /// Width for a left/right sidebar, height for a top/bottom one.
    public var sidebarThickness: Double = 180
    /// Space between tiles in the sidebar.
    public var tileSpacing: Double = 12
    /// Inset between the screen edge and the sidebar strip.
    public var sidebarInset: Double = 8
    public var ordering: WindowOrdering = .recent
    public var showBadges: Bool = true
    public var showAppIcons: Bool = true

    // Main content
    /// Gap between the sidebar and the content area.
    public var gap: Double = 8
    /// Margins around the content area (e.g. a right margin to keep desktop icons reachable).
    public var contentMargins: Insets = .all(8)
    /// Padding between the content area and the window placed in it.
    public var windowPadding: Insets = .all(0)

    // Behaviour
    public var animationSpeed: AnimationSpeed = .normal
    public var thumbnailMode: ThumbnailMode = .hoverRefresh
    /// Window IDs in the user's order, used when `ordering == .manual`.
    public var manualOrder: [UInt32] = []

    public init() {}

    /// Upper bounds the Settings UI offers; the layout engine clamps to these too.
    public static let maxPadding: Double = 200
    public static let thicknessRange: ClosedRange<Double> = 80...480

    // Decode field by field so adding a setting never resets the user's other settings.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings.init()
        sidebarPosition = (try? c.decode(SidebarPosition.self, forKey: .sidebarPosition)) ?? d.sidebarPosition
        sidebarThickness = (try? c.decode(Double.self, forKey: .sidebarThickness)) ?? d.sidebarThickness
        tileSpacing = (try? c.decode(Double.self, forKey: .tileSpacing)) ?? d.tileSpacing
        sidebarInset = (try? c.decode(Double.self, forKey: .sidebarInset)) ?? d.sidebarInset
        ordering = (try? c.decode(WindowOrdering.self, forKey: .ordering)) ?? d.ordering
        showBadges = (try? c.decode(Bool.self, forKey: .showBadges)) ?? d.showBadges
        showAppIcons = (try? c.decode(Bool.self, forKey: .showAppIcons)) ?? d.showAppIcons
        gap = (try? c.decode(Double.self, forKey: .gap)) ?? d.gap
        contentMargins = (try? c.decode(Insets.self, forKey: .contentMargins)) ?? d.contentMargins
        windowPadding = (try? c.decode(Insets.self, forKey: .windowPadding)) ?? d.windowPadding
        animationSpeed = (try? c.decode(AnimationSpeed.self, forKey: .animationSpeed)) ?? d.animationSpeed
        thumbnailMode = (try? c.decode(ThumbnailMode.self, forKey: .thumbnailMode)) ?? d.thumbnailMode
        manualOrder = (try? c.decode([UInt32].self, forKey: .manualOrder)) ?? d.manualOrder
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
    /// Called after every change (the window manager re-lays out).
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
