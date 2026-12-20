import Testing
@testable import OneStageCore

struct CommandParsingTests {
    @Test func everyCommandHasAUniqueName() {
        let names = CommandRegistry.all.map { $0.name.lowercased() }
        #expect(Set(names).count == names.count)
    }

    @Test func parsesWindowsIndexesAndText() throws {
        let group = try ParsedCommand.parse(CommandRequest(name: "group", arguments: ["12", "34"])).get()
        #expect(group.windows == [12, 34])
        let reorder = try ParsedCommand.parse(CommandRequest(name: "reorder", arguments: ["12", "3"])).get()
        #expect(reorder.windows == [12] && reorder.index == 3)
        let find = try ParsedCommand.parse(CommandRequest(name: "find", arguments: ["my", "notes"])).get()
        #expect(find.text == "my notes")
    }

    @Test func namesAreCaseInsensitive() throws {
        #expect(try ParsedCommand.parse(CommandRequest(name: "FOCUSNEXT")).get().spec.name == "focusNext")
    }

    @Test func anOptionalWindowMayBeLeftOut() throws {
        #expect(try ParsedCommand.parse(CommandRequest(name: "close")).get().windows.isEmpty)
    }

    @Test func badInputSaysWhy() {
        func error(_ r: CommandRequest) -> String? {
            if case .failure(let e) = ParsedCommand.parse(r) { return e.message }
            return nil
        }
        #expect(error(CommandRequest(name: "activate"))?.hasPrefix("Usage: activate <window>") == true)
        #expect(error(CommandRequest(name: "activate", arguments: ["abc"])) == "Not a window ID: abc")
        #expect(error(CommandRequest(name: "reorder", arguments: ["1", "-2"])) == "Not a place (0 or more): -2")
        #expect(error(CommandRequest(name: "focusNxt"))?.contains("Did you mean focusNext?") == true)
    }
}

struct WindowSearchTests {
    func entry(_ id: UInt32, _ title: String, app: String, position: Int?) -> WindowEntry {
        WindowEntry(id: id, isGroup: false, children: [], title: title, app: app, bundleID: nil, active: false, position: position)
    }

    @Test func matchesByTitleOrApp() {
        let entries = [entry(1, "Inbox", app: "Mail", position: 0), entry(2, "README.md", app: "Code", position: 1)]
        #expect(WindowSearch.best("readme", in: entries)?.id == 2)
        #expect(WindowSearch.best("mail", in: entries)?.id == 1)
        #expect(WindowSearch.best("zzz", in: entries) == nil)
    }

    @Test func aTiePrefersTheHigherTile() {
        let entries = [entry(1, "Notes", app: "A", position: 3), entry(2, "Notes", app: "A", position: 1)]
        #expect(WindowSearch.best("notes", in: entries)?.id == 2)
    }
}

struct SidebarWalkTests {
    @Test func withATileForTheActiveWindowItStepsAndWraps() {
        let tiles: [UInt32] = [1, 2, 3]
        #expect(SidebarWalk.neighbor(tiles: tiles, active: 2, cursor: nil, forward: true) == 3)
        #expect(SidebarWalk.neighbor(tiles: tiles, active: 3, cursor: nil, forward: true) == 1)
        #expect(SidebarWalk.neighbor(tiles: tiles, active: 1, cursor: nil, forward: false) == 3)
    }

    @Test func anEmptyMainAreaStartsAtAnEnd() {
        #expect(SidebarWalk.neighbor(tiles: [1, 2], active: nil, cursor: nil, forward: true) == 1)
        #expect(SidebarWalk.neighbor(tiles: [1, 2], active: nil, cursor: nil, forward: false) == 2)
        #expect(SidebarWalk.neighbor(tiles: [], active: 9, cursor: nil, forward: true) == nil)
    }

    /// Stage Manager order without a tile for the active window: the window left takes the clicked
    /// place. Walking forward must visit every window, never bounce.
    @Test func stageManagerOrderVisitsEveryWindow() {
        var active: UInt32 = 0, tiles: [UInt32] = [1, 2, 3], cursor: Int? = nil, visited: [UInt32] = []
        for _ in 0..<4 {
            let next = SidebarWalk.neighbor(tiles: tiles, active: active, cursor: cursor, forward: true)!
            let clicked = tiles.firstIndex(of: next)!
            cursor = SidebarWalk.cursor(afterSwitchTo: clicked, ordering: .stageManager)
            tiles[clicked] = active   // swapIn
            active = next
            visited.append(next)
        }
        #expect(visited == [1, 2, 3, 0])
    }

    /// Recent order: the window left goes to the top. One pass down visits every other window; at
    /// the bottom it wraps to the top tile, which by then is the most recent one.
    @Test func recentOrderVisitsEveryWindow() {
        var active: UInt32 = 0, tiles: [UInt32] = [1, 2, 3], cursor: Int? = nil, visited: [UInt32] = []
        for _ in 0..<3 {
            let next = SidebarWalk.neighbor(tiles: tiles, active: active, cursor: cursor, forward: true)!
            let clicked = tiles.firstIndex(of: next)!
            cursor = SidebarWalk.cursor(afterSwitchTo: clicked, ordering: .recent)
            tiles.remove(at: clicked)
            tiles.insert(active, at: 0)
            active = next
            visited.append(next)
        }
        #expect(visited == [1, 2, 3])
        #expect(SidebarWalk.neighbor(tiles: tiles, active: active, cursor: cursor, forward: true) == tiles.first)
    }

    @Test func backwardsAfterForwardsReturns() {
        // Stage Manager: 0 active, tiles [1, 2, 3]; forward to 1, then back.
        let cursor = SidebarWalk.cursor(afterSwitchTo: 0, ordering: .stageManager)
        #expect(SidebarWalk.neighbor(tiles: [0, 2, 3], active: 1, cursor: cursor, forward: false) == 0)
    }
}

struct ManualOrderArrangeTests {
    @Test func arrangePutsWindowsInTheGivenOrder() {
        var order = ManualOrder()
        order.update([.init(id: 1, app: "a"), .init(id: 2, app: "b"), .init(id: 3, app: "c")])
        order.arrange([3, 1, 2])
        #expect(order.ids == [3, 1, 2])
    }
}
