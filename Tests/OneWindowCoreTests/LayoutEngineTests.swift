import CoreGraphics
import Testing
@testable import OneWindowCore

@Suite struct LayoutEngineTests {
    let screen = CGRect(x: 0, y: 33, width: 1728, height: 1084)

    func settings(_ edit: (inout Settings) -> Void = { _ in }) -> Settings {
        var s = Settings()
        s.sidebarThickness = 200; s.gap = 10; s.sidebarInset = 0; s.contentMargins = .all(0)
        edit(&s)
        return s
    }

    @Test func leftSidebar() {
        let l = LayoutEngine.layout(screen: screen, settings: settings())
        #expect(l.sidebar == CGRect(x: 0, y: 33, width: 200, height: 1084))
        #expect(l.content == CGRect(x: 210, y: 33, width: 1518, height: 1084))
    }

    @Test func rightSidebarWithRightMarginForDesktopIcons() {
        let l = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarPosition = .right; $0.contentMargins = Insets(right: 100) })
        #expect(l.sidebar == CGRect(x: 1528, y: 33, width: 200, height: 1084))
        // The sidebar reserve (210) already exceeds the 100 margin, so the larger one wins.
        #expect(l.content.maxX == 1518)
    }

    @Test func leftSidebarAndRightMargin() {
        let l = LayoutEngine.layout(screen: screen, settings: settings { $0.contentMargins = Insets(right: 100) })
        #expect(l.content == CGRect(x: 210, y: 33, width: 1418, height: 1084))
    }

    @Test func topAndBottomSidebar() {
        let top = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarPosition = .top })
        #expect(top.sidebar == CGRect(x: 0, y: 33, width: 1728, height: 200))
        #expect(top.content == CGRect(x: 0, y: 243, width: 1728, height: 874))
        let bottom = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarPosition = .bottom })
        #expect(bottom.sidebar == CGRect(x: 0, y: 917, width: 1728, height: 200))
        #expect(bottom.content == CGRect(x: 0, y: 33, width: 1728, height: 874))
    }

    @Test func hiddenSidebarUsesMarginsOnly() {
        let l = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarPosition = .hidden; $0.contentMargins = .all(20) })
        #expect(l.sidebar == nil)
        #expect(l.content == CGRect(x: 20, y: 53, width: 1688, height: 1044))
    }

    @Test func sidebarInsetShrinksStripOnly() {
        let l = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarInset = 8 })
        #expect(l.sidebar == CGRect(x: 8, y: 41, width: 184, height: 1068))
        #expect(l.content.minX == 210)
    }

    @Test func thicknessIsClamped() {
        let l = LayoutEngine.layout(screen: screen, settings: settings { $0.sidebarThickness = 5000 })
        #expect(l.sidebar.map { Double($0.width) } == Settings.thicknessRange.upperBound)
    }

    @Test func resizableWindowFillsPaddedArea() {
        let content = CGRect(x: 210, y: 33, width: 1518, height: 1084)
        let f = LayoutEngine.windowFrame(content: content, padding: Insets(top: 10, left: 20, bottom: 30, right: 40),
                                         windowSize: CGSize(width: 300, height: 200), resizable: true)
        #expect(f == CGRect(x: 230, y: 43, width: 1458, height: 1044))
    }

    @Test func fixedWindowIsCentred() {
        let content = CGRect(x: 200, y: 0, width: 1000, height: 800)
        let f = LayoutEngine.windowFrame(content: content, padding: .all(0), windowSize: CGSize(width: 400, height: 300), resizable: false)
        #expect(f == CGRect(x: 500, y: 250, width: 400, height: 300))
    }

    @Test func oversizedFixedWindowPinnedTopLeft() {
        let content = CGRect(x: 200, y: 0, width: 300, height: 200)
        let f = LayoutEngine.windowFrame(content: content, padding: .all(0), windowSize: CGSize(width: 400, height: 300), resizable: false)
        #expect(f.origin == CGPoint(x: 200, y: 0))
    }

    @Test func paddingIsClamped() {
        let content = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let f = LayoutEngine.windowFrame(content: content, padding: .all(10_000), windowSize: .zero, resizable: true)
        #expect(f == CGRect(x: 200, y: 200, width: 600, height: 600))
    }

    @Test func tilesCentredWhenTheyFit() {
        let (frames, length) = LayoutEngine.tiles(count: 2, sidebarSize: CGSize(width: 180, height: 1000), vertical: true, spacing: 10, aspect: 1.6)
        #expect(frames.count == 2)
        #expect(frames[0].width == 160)
        #expect(frames[0].height == 100)
        // used = 2 * 110 + 10 = 230, lead = (1000 - 230) / 2 = 385
        #expect(frames[0].minY == 395)
        #expect(frames[1].minY == 505)
        #expect(length == 1000)
    }

    @Test func tilesScrollWhenTheyOverflow() {
        let (frames, length) = LayoutEngine.tiles(count: 20, sidebarSize: CGSize(width: 180, height: 1000), vertical: true, spacing: 10, aspect: 1.6)
        #expect(frames[0].minY == 10)
        #expect(length == 20 * 110 + 10)
    }

    @Test func horizontalTiles() {
        let (frames, _) = LayoutEngine.tiles(count: 1, sidebarSize: CGSize(width: 1700, height: 120), vertical: false, spacing: 10, aspect: 1.5)
        #expect(frames[0].height == 100)
        #expect(frames[0].width == 150)
        #expect(frames[0].minY == 10)
    }

    @Test func noTiles() {
        #expect(LayoutEngine.tiles(count: 0, sidebarSize: CGSize(width: 100, height: 100), vertical: true, spacing: 10, aspect: 1).frames.isEmpty)
    }
}
