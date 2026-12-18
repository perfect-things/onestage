import Foundation

/// The minimum a window needs to be ordered in the sidebar.
public protocol SortableWindow {
    var windowID: UInt32 { get }
    var sortTitle: String { get }
    /// Larger is more recent; 0 if never activated.
    var lastActivated: UInt64 { get }
}

public enum WindowSorting {
    public static func sorted<W: SortableWindow>(_ windows: [W], by ordering: WindowOrdering, manualOrder: [UInt32]) -> [W] {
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
        case .manual:
            // Windows the user placed keep their order; new ones go to the end, newest last.
            let index = Dictionary(manualOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            return windows.sorted { a, b in
                switch (index[a.windowID], index[b.windowID]) {
                case let (x?, y?): return x < y
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return a.windowID < b.windowID
                }
            }
        }
    }

    /// The manual order after dragging `moved` to position `to` in the currently displayed list.
    public static func move(_ moved: UInt32, to: Int, in displayed: [UInt32]) -> [UInt32] {
        var ids = displayed.filter { $0 != moved }
        ids.insert(moved, at: min(max(0, to), ids.count))
        return ids
    }
}
