import CoreGraphics
import Testing
@testable import OneWindowCore

@Suite struct LayoutEngineTests {
    let screen = CGRect(x: 0, y: 33, width: 1728, height: 1084)

    func settings(_ edit: (inout Settings) -> Void = { _ in }) -> Settings {
        var s = Settings()
        s.sidebarThickness = 173; s.mainMargins = .all(0)
        edit(&s)
        return s
    }

    @Test func leftSidebarIsAnEdgeStrip() {
        let l = LayoutEngine.layout(screen: screen, settings: settings())
        #expect(l.sidebar == CGRect(x: 0, y: 33, width: 173, height: 1084))
        #expect(l.content == CGRect(x: 173, y: 33, width: 1555, height: 1084))
    }

    @Test func marginsAddSpaceAroundTheMainWindowOnly() {
        let l = LayoutEngine.layout(screen: screen, settings: settings { $0.mainMargins = Insets(top: 10, left: 8, bottom: 12, right: 100) })
        #expect(l.sidebar == CGRect(x: 0, y: 33, width: 173, height: 1084))   // sidebar unchanged
        #expect(l.content == CGRect(x: 181, y: 43, width: 1447, height: 1062))
    }

    @Test func rightTopAndBottom() {
        let r = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarPosition = .right })
        #expect(r.sidebar == CGRect(x: 1555, y: 33, width: 173, height: 1084))
        #expect(r.content.maxX == 1555)
        let t = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarPosition = .top; $0.sidebarThickness = 108 })
        #expect(t.sidebar == CGRect(x: 0, y: 33, width: 1728, height: 108))
        #expect(t.content.minY == 141)
        let b = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarPosition = .bottom; $0.sidebarThickness = 108 })
        #expect(b.sidebar == CGRect(x: 0, y: 1009, width: 1728, height: 108))
        #expect(b.content.maxY == 1009)
    }

    @Test func sideSidebarSpansTheDisplayBehindMenuBarAndDock() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1190)
        for position in [SidebarPosition.left, .right] {
            let l = LayoutEngine.layout(screen: screen, display: display, settings: settings { $0.sidebarPosition = position })
            #expect(l.sidebar?.minY == 0 && l.sidebar?.maxY == 1190)
            #expect(l.covered == Insets(top: 33, bottom: 73))
            #expect(l.content.minY == 33 && l.content.maxY == 1117)   // the main window stays between them
        }
        for position in [SidebarPosition.top, .bottom, .hidden] {
            let s = settings { $0.sidebarPosition = position }
            #expect(LayoutEngine.layout(screen: screen, display: display, settings: s) == LayoutEngine.layout(screen: screen, settings: s))
        }
    }

    @Test func endTilesScrollClearOfTheMenuBarAndDock() {
        func tiles(_ count: Int, height: Double, covered: Insets) -> (frames: [CGRect], length: Double) {
            LayoutEngine.tiles(count: count, sidebarSize: CGSize(width: 180, height: height), vertical: true,
                               padding: .all(10), gap: 10, aspect: 1.6, covered: covered)
        }
        let covered = Insets(top: 33, bottom: 120)      // a Dock taller than any padding
        // Overflowing: at either end of the scroll, the end tile is clear.
        let many = tiles(20, height: 1153, covered: covered)
        #expect(many.frames[0].minY == 43)
        #expect(many.length - many.frames[19].maxY == 130)
        // Fitting: tiles stay centred between the menu bar and the Dock, and nothing scrolls.
        let few = tiles(2, height: 1153, covered: covered)
        #expect(few.frames == tiles(2, height: 1000, covered: Insets()).frames.map { $0.offsetBy(dx: 0, dy: 33) })
        #expect(few.length == 1153)
    }

    @Test func hiddenSidebarUsesMarginsOnly() {
        let l = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarPosition = .hidden; $0.mainMargins = .all(20) })
        #expect(l.sidebar == nil)
        #expect(l.content == CGRect(x: 20, y: 53, width: 1688, height: 1044))
    }

    @Test func thicknessAndMarginsAreClamped() {
        let l = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarThickness = 900; $0.mainMargins = .all(10_000) })
        #expect(l.sidebar?.width == 600)
        #expect(abs(l.content.minX - 700) < 0.001)       // margins at most 100
        #expect(LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarThickness = 20 }).sidebar?.width == 100)
        let small = CGRect(x: 0, y: 0, width: 1000, height: 700)
        #expect(LayoutEngine.layout(screen: small, settings: settings { $0.sidebarThickness = 600 }).sidebar?.width == 500)   // half the screen
    }

    @Test func resizableWindowFillsContent() {
        let c = CGRect(x: 181, y: 43, width: 1447, height: 1062)
        #expect(LayoutEngine.windowFrame(content: c, windowSize: CGSize(width: 300, height: 200), resizable: true) == c)
    }

    @Test func fixedWindowIsCentred() {
        let c = CGRect(x: 200, y: 0, width: 1000, height: 800)
        #expect(LayoutEngine.windowFrame(content: c, windowSize: CGSize(width: 400, height: 300), resizable: false)
                == CGRect(x: 500, y: 250, width: 400, height: 300))
    }

    @Test func oversizedFixedWindowPinnedTopLeft() {
        let c = CGRect(x: 200, y: 0, width: 300, height: 200)
        #expect(LayoutEngine.windowFrame(content: c, windowSize: CGSize(width: 400, height: 300), resizable: false).origin
                == CGPoint(x: 200, y: 0))
    }

    @Test func halvesFillTheContentWithTheGapBetween() {
        let c = CGRect(x: 215, y: 41, width: 1505, height: 994)
        let l = LayoutEngine.half(of: c, .left, gap: 8), r = LayoutEngine.half(of: c, .right, gap: 8)
        #expect(l.minX == c.minX && r.maxX == c.maxX && l.size == r.size && l.height == c.height)
        #expect(r.minX - l.maxX >= 8 && r.minX - l.maxX < 10)      // whole points only
    }

    @Test func gapIsOnlyBetweenTiles() {
        let (frames, length) = LayoutEngine.tiles(count: 2, sidebarSize: CGSize(width: 180, height: 1000), vertical: true,
                                                  padding: Insets(top: 10, left: 20, bottom: 10, right: 20), gap: 30, aspect: 1.4)
        #expect(frames.count == 2)
        #expect(frames[0].minX == 20 && frames[0].width == 140)     // padding left/right only
        #expect(frames[0].height == 100)
        #expect(frames[1].minY - frames[0].maxY == 30)              // the gap
        // used = 2 × 100 + 30 = 230; centred in 1000 − 20 = 980: lead = 10 + 375
        #expect(frames[0].minY == 385)
        #expect(length == 1000)
    }

    @Test func tilesScrollWhenTheyOverflow() {
        let (frames, length) = LayoutEngine.tiles(count: 20, sidebarSize: CGSize(width: 180, height: 1000), vertical: true,
                                                  padding: .all(10), gap: 10, aspect: 1.6)
        #expect(frames[0].minY == 10)
        #expect(length == 20 * 100 + 19 * 10 + 20)
    }

    @Test func labelHeightAddsToTileButNotPicture() {
        let (frames, _) = LayoutEngine.tiles(count: 1, sidebarSize: CGSize(width: 180, height: 1000), vertical: true,
                                             padding: .all(20), gap: 0, aspect: 1.4, labelHeight: 18)
        #expect(abs(frames[0].height - 118) < 0.001)
    }

    @Test func horizontalTiles() {
        let (frames, _) = LayoutEngine.tiles(count: 1, sidebarSize: CGSize(width: 1700, height: 120), vertical: false,
                                             padding: .all(10), gap: 10, aspect: 1.5)
        #expect(frames[0].height == 100)
        #expect(frames[0].width == 150)
        #expect(frames[0].minY == 10)
    }

    @Test func aspectFitCentresAndKeepsRatio() {
        let r = LayoutEngine.aspectFit(CGSize(width: 1372, height: 994), in: CGRect(x: 10, y: 20, width: 144, height: 86))
        #expect(abs(r.width / r.height - 1372.0 / 994.0) < 0.001)
        #expect(abs(r.height - 86) < 0.001)
        #expect(abs(r.midX - 82) < 0.001)
    }

    @Test func noTiles() {
        #expect(LayoutEngine.tiles(count: 0, sidebarSize: CGSize(width: 100, height: 100), vertical: true,
                                   padding: .all(0), gap: 0, aspect: 1).frames.isEmpty)
    }

    @Test func grownKeepsCentreAndProportions() {
        let r = CGRect(x: 10, y: 20, width: 200, height: 100)
        #expect(LayoutEngine.grown(r, by: 0.1, room: 50) == CGRect(x: 0, y: 15, width: 220, height: 110))
    }

    @Test func grownStaysWithinTheRoom() {
        let r = CGRect(x: 10, y: 20, width: 200, height: 100)
        #expect(LayoutEngine.grown(r, by: 0.1, room: 5) == CGRect(x: 5, y: 17.5, width: 210, height: 105))
        #expect(LayoutEngine.grown(r, by: 0.1, room: 0) == r)
    }

    @Test func fitLeavesAWindowInsideAlone() {
        let content = CGRect(x: 200, y: 40, width: 1000, height: 800)
        let f = CGRect(x: 300, y: 100, width: 500, height: 400)
        #expect(LayoutEngine.fit(f, into: content, resizable: true) == f)
    }

    @Test func fitMovesAWindowOffTheSidebar() {
        let content = CGRect(x: 200, y: 40, width: 1000, height: 800)
        let f = CGRect(x: 50, y: 100, width: 500, height: 400)
        #expect(LayoutEngine.fit(f, into: content, resizable: true) == CGRect(x: 200, y: 100, width: 500, height: 400))
    }

    @Test func fitShrinksAResizableWindowThatIsTooBig() {
        let content = CGRect(x: 200, y: 40, width: 1000, height: 800)
        let f = CGRect(x: 0, y: 0, width: 1400, height: 900)
        #expect(LayoutEngine.fit(f, into: content, resizable: true) == content)
        // A fixed-size one keeps its size, pinned to the top-left corner.
        #expect(LayoutEngine.fit(f, into: content, resizable: false) == CGRect(x: 200, y: 40, width: 1400, height: 900))
    }
}
