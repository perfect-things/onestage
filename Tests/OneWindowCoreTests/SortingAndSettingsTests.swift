import CoreGraphics
import Foundation
import Testing
@testable import OneWindowCore

struct W: SortableWindow {
    let windowID: UInt32
    let sortTitle: String
    let lastActivated: UInt64
}

@Suite struct WindowSortingTests {
    let ws = [W(windowID: 3, sortTitle: "Safari Apple", lastActivated: 5),
              W(windowID: 1, sortTitle: "Terminal zsh", lastActivated: 9),
              W(windowID: 2, sortTitle: "notes", lastActivated: 0),
              W(windowID: 4, sortTitle: "Mail Inbox", lastActivated: 0)]

    @Test func recentFirstThenStableByID() {
        #expect(WindowSorting.sorted(ws, by: .recent, manualOrder: []).map(\.windowID) == [1, 3, 2, 4])
    }

    @Test func alphabeticalIgnoresCase() {
        #expect(WindowSorting.sorted(ws, by: .alphabetical, manualOrder: []).map(\.windowID) == [4, 2, 3, 1])
    }

    @Test func manualKeepsUserOrderAndAppendsNew() {
        #expect(WindowSorting.sorted(ws, by: .manual, manualOrder: [4, 1, 99]).map(\.windowID) == [4, 1, 2, 3])
    }

    @Test func move() {
        #expect(WindowSorting.move(3, to: 0, in: [1, 2, 3]) == [3, 1, 2])
        #expect(WindowSorting.move(1, to: 10, in: [1, 2, 3]) == [2, 3, 1])
    }
}

@Suite struct SettingsTests {
    @Test func roundTrip() throws {
        var s = Settings()
        s.sidebarPosition = .bottom; s.contentMargins = Insets(right: 100); s.thumbnailMode = .liveSmooth
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test func missingAndUnknownFieldsFallBackToDefaults() throws {
        let json = #"{"sidebarPosition":"right","thumbnailMode":"somethingNew","gap":24}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(s.sidebarPosition == .right)
        #expect(s.gap == 24)
        #expect(s.thumbnailMode == .hoverRefresh)
        #expect(s.sidebarThickness == Settings().sidebarThickness)
    }

    @Test func defaultThumbnailModeIsHoverRefresh() {
        #expect(Settings().thumbnailMode == .hoverRefresh)
        #expect(ThumbnailMode.hoverRefresh.liveFPS == nil)
    }

    @MainActor @Test func storePersists() {
        let defaults = UserDefaults(suiteName: "onewindow.tests.\(UUID())")!
        let store = SettingsStore(defaults: defaults)
        store.settings.gap = 42
        #expect(SettingsStore(defaults: defaults).settings.gap == 42)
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
