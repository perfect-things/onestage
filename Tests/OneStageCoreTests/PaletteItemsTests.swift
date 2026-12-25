import Testing
@testable import OneStageCore

struct PaletteItemsTests {
    func entry(_ id: UInt32, _ title: String, app: String? = "App", active: Bool = false, group: [UInt32] = []) -> WindowEntry {
        WindowEntry(id: id, isGroup: !group.isEmpty, children: group, title: title, app: group.isEmpty ? app : nil,
                    bundleID: nil, active: active, position: nil)
    }

    @Test func withNoQueryWindowsComeFirstTheActiveOneLastThenCommands() {
        let entries = [entry(1, "Active", active: true), entry(2, "Other")]
        let items = PaletteItems.items("", mode: .root, entries: entries)
        #expect(items.prefix(2).map(\.id) == ["w2", "w1"])
        #expect(items.dropFirst(2).allSatisfy { if case .command = $0 { true } else { false } })
        #expect(!items.contains { ["clist", "cfind", "cpalette", "cactivate"].contains($0.id) })
    }

    @Test func aQueryMatchesWindowsAndCommandsBestFirst() {
        let entries = [entry(1, "Inbox", app: "Mail"), entry(2, "Notes")]
        #expect(PaletteItems.items("inbox", mode: .root, entries: entries).first?.id == "w1")
        #expect(PaletteItems.items("focus next", mode: .root, entries: entries).first?.id == "cfocusNext")
        #expect(PaletteItems.items("zzzz", mode: .root, entries: entries).isEmpty)
    }

    @Test func groupWithPicksSingleWindowsBesideASingleActiveOne() throws {
        let group = try #require(CommandRegistry.spec(named: "group"))
        let entries = [entry(1, "A", active: true), entry(2, "B"), entry(3, "C + D", group: [3, 4])]
        #expect(PaletteItems.items("", mode: .pick(group), entries: entries).map(\.id) == ["w2"])
        let inGroup = [entry(3, "C + D", active: true, group: [3, 4]), entry(2, "B")]
        guard case .note? = PaletteItems.items("", mode: .pick(group), entries: inGroup).first else { Issue.record("no note"); return }
    }

    @Test func activatePicksAnyButTheActiveOne() throws {
        let activate = try #require(CommandRegistry.spec(named: "activate"))
        let entries = [entry(1, "A", active: true), entry(2, "B"), entry(3, "C + D", group: [3, 4])]
        #expect(PaletteItems.items("", mode: .pick(activate), entries: entries).map(\.id) == ["w2", "w3"])
    }

    @Test func theAppsOwnCommandsAreListedAndPauseReadsResumeWhilePaused() {
        func titles(paused: Bool) -> [String] { PaletteItems.items("", mode: .root, entries: [], paused: paused).map(\.title) }
        #expect(titles(paused: false).suffix(3) == ["Settings…", "Pause", "Quit OneStage"])
        #expect(titles(paused: true).suffix(3) == ["Settings…", "Resume", "Quit OneStage"])
        #expect(PaletteItems.items("pause", mode: .root, entries: [], paused: true).first?.id == "cpause")
    }

    @Test func theSelectionWraps() {
        #expect(PaletteItems.move(0, by: -1, count: 3) == 2)
        #expect(PaletteItems.move(2, by: 1, count: 3) == 0)
        #expect(PaletteItems.move(0, by: 1, count: 0) == 0)
    }
}
