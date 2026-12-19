import Foundation

public enum Side: Sendable { case left, right
    public var opposite: Side { self == .left ? .right : .left }
}

/// Two windows that share the main area side by side and act as one sidebar tile.
public struct WindowPair: Equatable, Sendable {
    public var left: UInt32, right: UInt32
    public var members: [UInt32] { [left, right] }
    public func contains(_ id: UInt32) -> Bool { left == id || right == id }
    public func other(than id: UInt32) -> UInt32 { id == left ? right : left }
    public func side(of id: UInt32) -> Side { id == left ? .left : .right }
    public func window(at side: Side) -> UInt32 { side == .left ? left : right }
}

/// The window groups. Every window is either in one pair or on its own. A pair's tile goes by
/// its left window's ID (`tileID`), so the sidebar's order stays a list of window IDs.
/// In memory only: window IDs don't survive a relaunch of the apps.
public struct WindowPairs: Equatable, Sendable {
    public private(set) var all: [WindowPair] = []
    public init() {}

    public func pair(of id: UInt32) -> WindowPair? { all.first { $0.contains(id) } }
    /// The windows shown together with `id`, itself included; left to right.
    public func members(with id: UInt32) -> [UInt32] { pair(of: id)?.members ?? [id] }
    public func tileID(of id: UInt32) -> UInt32 { pair(of: id)?.left ?? id }

    /// Puts `id` beside `other`. Pairs either of them was in are broken up.
    public mutating func join(_ id: UInt32, at side: Side, with other: UInt32) {
        guard id != other else { return }
        all.removeAll { $0.contains(id) || $0.contains(other) }
        all.append(side == .left ? WindowPair(left: id, right: other) : WindowPair(left: other, right: id))
    }

    /// Breaks up the pair `id` is in.
    /// - Returns: the window that is left on its own.
    @discardableResult
    public mutating func remove(_ id: UInt32) -> UInt32? {
        guard let i = all.firstIndex(where: { $0.contains(id) }) else { return nil }
        return all.remove(at: i).other(than: id)
    }
}
