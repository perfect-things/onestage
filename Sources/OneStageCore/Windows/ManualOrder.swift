import Foundation

/// The "Manual" order of the sidebar: the places the user dragged windows to.
///
/// Every window has a place, the active ones too, so switching never changes the order. An app keeps
/// one place after its last window is gone: window IDs don't survive a relaunch, so a new window
/// of the app takes that place. Saved, so the order also survives restarts.
public struct ManualOrder: Codable, Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        public let id: UInt32, app: String
        public init(id: UInt32, app: String) { self.id = id; self.app = app }
    }
    struct Place: Codable, Equatable, Sendable {
        let app: String
        /// nil: kept for the app's next window.
        var window: UInt32?
    }
    private(set) var places: [Place] = []

    public init() {}

    /// The windows in order.
    public var ids: [UInt32] { places.compactMap(\.window) }

    /// Takes in the windows that exist now. New ones take a place kept for their app, else go last.
    public mutating func update(_ windows: [Window]) {
        let app = Dictionary(windows.map { ($0.id, $0.app) }, uniquingKeysWith: { a, _ in a })
        // After a restart an ID can belong to another app's window.
        for i in places.indices { if let id = places[i].window, app[id] != places[i].app { places[i].window = nil } }
        let known = Set(ids)
        for w in windows where !known.contains(w.id) {
            if let i = places.firstIndex(where: { $0.window == nil && $0.app == w.app }) {
                places[i].window = w.id
            } else {
                places.append(Place(app: w.app, window: w.id))
            }
        }
        // One kept place per app, and only while it has no window.
        var taken = Set(places.filter { $0.window != nil }.map(\.app))
        places.removeAll { $0.window == nil && !taken.insert($0.app).inserted }
    }

    /// Moves `windows` (a tile's, staying in order) before the first of `next`, or to the end.
    public mutating func move(_ windows: [UInt32], before next: [UInt32]) {
        let moving = take(windows)
        places.insert(contentsOf: moving, at: places.firstIndex { $0.window.map(next.contains) ?? false } ?? places.count)
    }

    /// Moves `window` right after `other`: the two windows of a pair stay neighbours.
    public mutating func move(_ window: UInt32, after other: UInt32) {
        guard window != other else { return }
        let moving = take([window])
        places.insert(contentsOf: moving, at: places.firstIndex { $0.window == other }.map { $0 + 1 } ?? places.count)
    }

    /// Puts the windows in this order, after places kept for apps without a window.
    public mutating func arrange(_ windows: [UInt32]) {
        for id in windows { move([id], before: []) }
    }

    public mutating func swap(_ a: UInt32, _ b: UInt32) {
        guard let i = places.firstIndex(where: { $0.window == a }), let j = places.firstIndex(where: { $0.window == b }) else { return }
        places.swapAt(i, j)
    }

    private mutating func take(_ windows: [UInt32]) -> [Place] {
        let taken = places.filter { $0.window.map(windows.contains) ?? false }
        places.removeAll { $0.window.map(windows.contains) ?? false }
        return taken
    }
}
