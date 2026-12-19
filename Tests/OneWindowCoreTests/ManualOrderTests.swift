import Foundation
import Testing
@testable import OneWindowCore

@Suite struct ManualOrderTests {
    private func order(_ windows: [(UInt32, String)]) -> ManualOrder {
        var o = ManualOrder(); o.update(windows.map { .init(id: $0.0, app: $0.1) }); return o
    }
    private let abc: [(UInt32, String)] = [(1, "a"), (2, "b"), (3, "c")]

    @Test func newWindowsGoLast() {
        var o = order(abc)
        o.move([3], before: [1])
        o.update([1, 2, 3, 4].map { .init(id: $0, app: ["a", "b", "c", "d"][Int($0) - 1]) })
        #expect(o.ids == [3, 1, 2, 4])
    }

    @Test func movingATile() {
        var o = order(abc)
        o.move([1], before: [3]); #expect(o.ids == [2, 1, 3])
        o.move([2], before: []); #expect(o.ids == [1, 3, 2])
        o.move([1, 3], before: []); #expect(o.ids == [2, 1, 3])      // a pair moves as one
        o.move([2], before: [3, 1]); #expect(o.ids == [2, 1, 3])     // before a pair: before its first
        o.move(2, after: 3); #expect(o.ids == [1, 3, 2])
        o.swap(1, 2); #expect(o.ids == [2, 3, 1])
        o.swap(1, 9); #expect(o.ids == [2, 3, 1])
    }

    @Test func aReopenedAppGetsItsPlaceBack() {
        var o = order(abc)
        o.update([.init(id: 1, app: "a"), .init(id: 3, app: "c")])
        #expect(o.ids == [1, 3])
        o.update([.init(id: 1, app: "a"), .init(id: 3, app: "c"), .init(id: 9, app: "b")])
        #expect(o.ids == [1, 9, 3])
    }

    @Test func onePlaceIsKeptPerApp() {
        var o = order([(1, "a"), (2, "b"), (3, "b"), (4, "c")])
        o.update([.init(id: 1, app: "a"), .init(id: 3, app: "b"), .init(id: 4, app: "c")])
        #expect(o.places.count == 3)                                   // b still has a window
        o.update([.init(id: 1, app: "a"), .init(id: 4, app: "c")])
        #expect(o.places.count == 3 && o.ids == [1, 4])
        o.update([])
        #expect(o.places.map(\.app) == ["a", "b", "c"])
    }

    @Test func afterARestart() throws {
        var o = order(abc)
        o.move([3], before: [1])
        var restored = try JSONDecoder().decode(ManualOrder.self, from: JSONEncoder().encode(o))
        #expect(restored == o)
        // New IDs; 3 is now another app's window.
        restored.update([.init(id: 3, app: "b"), .init(id: 7, app: "a"), .init(id: 8, app: "c")])
        #expect(restored.ids == [8, 7, 3])
    }
}
