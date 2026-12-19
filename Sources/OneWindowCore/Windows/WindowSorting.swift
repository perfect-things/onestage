import Foundation

/// The minimum a window needs to be ordered in the sidebar.
public protocol SortableWindow {
    var windowID: UInt32 { get }
    var sortTitle: String { get }
    /// Larger is more recent; 0 if never activated.
    var lastActivated: UInt64 { get }
}

public enum WindowSorting {
    public static func sorted<W: SortableWindow>(_ windows: [W], by ordering: WindowOrdering, stripOrder: [UInt32]) -> [W] {
        switch ordering {
        case .recent:
            // Most recent first; never-activated windows keep a stable order by ID after them.
            return windows.sorted { a, b in
                a.lastActivated != b.lastActivated ? a.lastActivated > b.lastActivated : a.windowID < b.windowID
            }
        case .alphabetical:
            return windows.sorted { a, b in
                let r = a.sortTitle.localizedStandardCompare(b.sortTitle)
                return r == .orderedSame ? a.windowID < b.windowID : r == .orderedAscending
            }
        case .stageManager, .manual:
            // The strip's own order; windows not in it yet (new ones) go first, newest first.
            let index = Dictionary(stripOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            return windows.sorted { a, b in
                switch (index[a.windowID], index[b.windowID]) {
                case let (x?, y?): return x < y
                case (_?, nil): return false
                case (nil, _?): return true
                case (nil, nil): return a.windowID > b.windowID
                }
            }
        }
    }

    /// The active window folded into the strip (desktop shown): it goes to the top.
    public static func fold(_ id: UInt32, in order: [UInt32]) -> [UInt32] {
        [id] + order.filter { $0 != id }
    }

    /// `id` put into the strip at `index` (dragged there).
    public static func insert(_ id: UInt32, at index: Int, in order: [UInt32]) -> [UInt32] {
        var order = order.filter { $0 != id }
        order.insert(id, at: min(max(index, 0), order.count))
        return order
    }

    /// `new` takes the slot of `old`.
    public static func replace(_ old: UInt32, with new: UInt32, in order: [UInt32]) -> [UInt32] {
        order.filter { $0 != new || new == old }.map { $0 == old ? new : $0 }
    }

    /// `a` and `b` trade places; one that isn't in the strip gives its place up for nothing.
    public static func swap(_ a: UInt32, _ b: UInt32, in order: [UInt32]) -> [UInt32] {
        order.map { $0 == a ? b : $0 == b ? a : $0 }
    }

    /// The strip with every window standing for its tile, once each: a pair may have changed sides.
    public static func tiles(_ order: [UInt32], tileID: (UInt32) -> UInt32) -> [UInt32] {
        var seen = Set<UInt32>()
        return order.map(tileID).filter { seen.insert($0).inserted }
    }

    /// Stage Manager's rule for a switch: the window left (`outgoing`) takes the slot of the one
    /// clicked (`incoming`); if the clicked one had no slot, the left one goes to the top.
    public static func swapIn(_ outgoing: UInt32?, for incoming: UInt32, in order: [UInt32]) -> [UInt32] {
        var order = order.filter { $0 != outgoing }
        guard let outgoing else { return order.filter { $0 != incoming } }
        if let k = order.firstIndex(of: incoming) { order[k] = outgoing } else { order.insert(outgoing, at: 0) }
        return order
    }
}
