import CoreGraphics
import Foundation
import Testing
@testable import OneStageCore

struct W: SortableWindow {
    let windowID: UInt32
    let lastActivated: UInt64
}

@Suite struct WindowSortingTests {
    let ws = [W(windowID: 3, lastActivated: 5),
              W(windowID: 1, lastActivated: 9),
              W(windowID: 2, lastActivated: 0),
              W(windowID: 4, lastActivated: 0)]

    @Test func recentFirstThenStableByID() {
        #expect(WindowSorting.sorted(ws, by: .recent, stripOrder: []).map(\.windowID) == [1, 3, 2, 4])
    }

    @Test func stageManagerKeepsStripOrderAndPutsNewFirst() {
        #expect(WindowSorting.sorted(ws, by: .stageManager, stripOrder: [1, 3]).map(\.windowID) == [4, 2, 1, 3])
    }

    @Test func swapPutsTheWindowLeftInTheClickedSlot() {
        // Strip [B, C, D] with A active; click C: A takes C's slot, nothing else moves.
        #expect(WindowSorting.swapIn(1, for: 3, in: [2, 3, 4]) == [2, 1, 4])
        // Clicked window had no slot (e.g. activated by ⌘Tab): the window left goes on top.
        #expect(WindowSorting.swapIn(1, for: 9, in: [2, 3]) == [1, 2, 3])
        // Nothing was active: the clicked window just leaves the strip.
        #expect(WindowSorting.swapIn(nil, for: 3, in: [2, 3, 4]) == [2, 4])
    }


    @Test func foldPutsTheWindowOnTop() {
        #expect(WindowSorting.fold(3, in: [1, 2]) == [3, 1, 2])
        #expect(WindowSorting.fold(2, in: [1, 2]) == [2, 1])
    }
}

@Suite struct WindowPairsTests {
    @Test func joiningPutsTheWindowOnTheChosenSide() {
        var p = WindowPairs()
        p.join(2, at: .right, with: 1)
        #expect(p.members(with: 1) == [1, 2] && p.members(with: 2) == [1, 2])
        #expect(p.tileID(of: 2) == 1)
        p.join(2, at: .left, with: 1)                  // swap sides
        #expect(p.all == [WindowPair(left: 2, right: 1)])
        #expect(p.members(with: 9) == [9] && p.tileID(of: 9) == 9)
    }

    @Test func aWindowIsInOnePairOnly() {
        var p = WindowPairs()
        p.join(1, at: .left, with: 2)
        p.join(3, at: .left, with: 4)
        p.join(3, at: .left, with: 2)                  // 3 replaces 1; 4 is on its own
        #expect(p.all == [WindowPair(left: 3, right: 2)])
        p.join(3, at: .left, with: 3)
        #expect(p.all.count == 1)
    }

    @Test func removingLeavesTheOther() {
        var p = WindowPairs()
        p.join(1, at: .left, with: 2)
        #expect(p.remove(1) == 2)
        #expect(p.all.isEmpty && p.remove(1) == nil)
    }

    @Test func stripSlots() {
        #expect(WindowSorting.insert(9, at: 1, in: [1, 2]) == [1, 9, 2])
        #expect(WindowSorting.insert(1, at: 99, in: [1, 2]) == [2, 1])
        #expect(WindowSorting.replace(1, with: 9, in: [1, 2]) == [9, 2])
    }

    @Test func stripWithActiveTiles() {
        #expect(WindowSorting.swap(1, 3, in: [1, 2, 3]) == [3, 2, 1])
        #expect(WindowSorting.swap(1, 9, in: [1, 2]) == [9, 2])
        // The pair 1|2 became 2|1: its tile goes by 2 now, in the same place.
        #expect(WindowSorting.tiles([5, 1, 6]) { $0 == 1 ? 2 : $0 } == [5, 2, 6])
        #expect(WindowSorting.tiles([1, 5, 2]) { $0 == 1 ? 2 : $0 } == [2, 5])
    }
}

@Suite struct SettingsTests {
    @Test func roundTrip() throws {
        var s = Settings()
        s.sidebarPosition = .bottom; s.mainMargins = Insets(right: 100); s.ordering = .recent
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test func widthsSavedAsAShareOfTheScreenBecomePoints() throws {
        #expect(Settings.thickness(share: 0.1, of: 1728) == 170)
        #expect(Settings.thickness(share: 0.5, of: 3840) == 600)
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"sidebarSize":0.5,"ordering":"alphabetical"}"#.utf8))
        #expect(old.sidebarThickness > 200 && old.ordering == .stageManager)
        let new = try JSONDecoder().decode(Settings.self, from: Data(#"{"sidebarSize":0.5,"sidebarThickness":130}"#.utf8))
        #expect(new.sidebarThickness == 130)
    }

    @Test func missingAndUnknownFieldsFallBackToDefaults() throws {
        let json = #"{"sidebarPosition":"right","ordering":"someday","tileGap":24,"removedSetting":1}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(s.sidebarPosition == .right)
        #expect(s.tileGap == 24)
        #expect(s.ordering == .stageManager)                    // "someday" no longer exists
        #expect(s.sidebarThickness == 200)
    }

    @Test func defaults() {
        #expect(Settings().ordering == .stageManager)
        #expect(Settings().showMenuBarIcon)
        #expect(Settings().animationSpeed == .normal)
    }

    @MainActor @Test func storePersists() {
        let defaults = UserDefaults(suiteName: "onestage.tests.\(UUID())")!
        let store = SettingsStore(defaults: defaults)
        store.settings.tileGap = 42
        #expect(SettingsStore(defaults: defaults).settings.tileGap == 42)
    }
}

@Suite struct FrameCheckTests {
    @Test func safariVideoBlackIsRejected() {
        #expect(!FrameCheck.isUsable(meanLuminance: 5))       // measured: covered Safari video
        #expect(FrameCheck.isUsable(meanLuminance: 270))      // measured: same window visible
    }

    @Test func darkButNotBlackIsKept() {
        #expect(FrameCheck.isUsable(meanLuminance: 60))       // a dark-mode window
    }

    @Test func meanOfSolidImages() throws {
        func solid(_ v: UInt8) -> CGImage {
            let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(red: CGFloat(v) / 255, green: CGFloat(v) / 255, blue: CGFloat(v) / 255, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            return ctx.makeImage()!
        }
        #expect(!FrameCheck.isUsable(solid(0)))
        #expect(FrameCheck.isUsable(solid(255)))
        #expect(abs(FrameCheck.meanLuminance(solid(255)) - 765) < 1)
    }
}

struct ShortcutSettingsTests {
    @Test func fullSizeHasItsShortcutByDefaultAndShortcutsSurviveARoundTrip() throws {
        var s = Settings()
        #expect(s.shortcuts == ["fullSize": .fullSizeDefault, "palette": .paletteDefault])
        #expect(HotKeyCombo.fullSizeDefault.displayString == "⌃⌥↩")
        s.shortcuts["focusNext"] = HotKeyCombo(keyCode: 3, carbonModifiers: 256)   // ⌘F
        s.shortcuts["fullSize"] = nil
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        #expect(back.shortcuts == s.shortcuts)
    }

    @Test func aRemovedDefaultStaysRemovedAndANewOneArrives() throws {
        var s = Settings()
        s.shortcuts["palette"] = nil
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        #expect(back.shortcuts["palette"] == nil && back.shortcuts["fullSize"] == .fullSizeDefault)
        // Saved by 0.2.x: shortcuts without the palette, and no record of defaults given.
        let older = #"{"shortcuts": {"fullSize": {"keyCode": 36, "carbonModifiers": 6144}}}"#
        #expect(try JSONDecoder().decode(Settings.self, from: Data(older.utf8)).shortcuts["palette"] == .paletteDefault)
    }

    @Test func theOldFullSizeSettingIsCarriedOver() throws {
        let old = #"{"fullSizeShortcut": {"keyCode": 3, "carbonModifiers": 256}, "groupGap": 12}"#
        let back = try JSONDecoder().decode(Settings.self, from: Data(old.utf8))
        #expect(back.shortcuts == ["fullSize": HotKeyCombo(keyCode: 3, carbonModifiers: 256), "palette": .paletteDefault] && back.groupGap == 12)
    }

    @Test func aPlainKeyIsRefused() {
        #expect(HotKeyCombo(keyCode: 3, carbonModifiers: 0).problem != nil)
        #expect(HotKeyCombo.fullSizeDefault.problem == nil)
    }

    @Test func shortcutsCoverThePaletteAndItsCommands() {
        let names = CommandRegistry.shortcuttable.map(\.name)
        #expect(names.contains("fullSize") && names.contains("focusNext") && names.contains("palette"))
        #expect(names.contains("activate") && names.contains("group"))   // they open the palette's list
        #expect(!names.contains("list") && !names.contains("find") && !names.contains("reorder"))
    }
}
