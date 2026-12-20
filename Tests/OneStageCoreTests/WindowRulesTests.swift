import CoreGraphics
import Testing
@testable import OneStageCore

struct WindowRulesTests {
    let target = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let delays: [Double] = [0.2, 0.3]

    @Test func aFrameWithinTwoPointsIsSettled() {
        let live = CGRect(x: 1, y: 0, width: 999, height: 800)
        #expect(WindowRules.frameVerdict(live: live, target: target, check: 0, delays: delays, inPair: false, widthSlack: 12) == .settled)
    }

    @Test func aMovedWindowIsCorrectedAndCheckedAgainAtGrowingIntervals() {
        let live = CGRect(x: 300, y: 0, width: 1000, height: 800)
        #expect(WindowRules.frameVerdict(live: live, target: target, check: 0, delays: delays, inPair: false, widthSlack: 12) == .correct(checkAgainIn: 0.2))
        #expect(WindowRules.frameVerdict(live: live, target: target, check: 1, delays: delays, inPair: false, widthSlack: 12) == .correct(checkAgainIn: 0.3))
    }

    @Test func afterTheLastCheckAWindowIsLeftOrLeavesItsPair() {
        let wide = CGRect(x: 0, y: 0, width: 1013, height: 800)
        #expect(WindowRules.frameVerdict(live: wide, target: target, check: 2, delays: delays, inPair: false, widthSlack: 12) == .giveUp)
        #expect(WindowRules.frameVerdict(live: wide, target: target, check: 2, delays: delays, inPair: true, widthSlack: 12) == .tooWideForPair(width: 1013))
        let slightlyWide = CGRect(x: 0, y: 0, width: 1010, height: 800)
        #expect(WindowRules.frameVerdict(live: slightlyWide, target: target, check: 2, delays: delays, inPair: true, widthSlack: 12) == .giveUp)
    }

    @Test func relayoutPutsAwayVisibleInactiveWindows() {
        let windows: [WindowRules.Listed] = [
            .init(id: 1, pid: 10, isVisible: true),    // active
            .init(id: 2, pid: 10, isVisible: true),    // same app, inactive
            .init(id: 3, pid: 20, isVisible: true),
            .init(id: 4, pid: 30, isVisible: false),   // already away
        ]
        #expect(WindowRules.toPutAway(windows, active: [1], frontPID: 10).sorted() == [2, 3])
    }

    @Test func relayoutSparesTheFrontmostAppWhenItIsNotActive() {
        let windows: [WindowRules.Listed] = [.init(id: 1, pid: 10, isVisible: true), .init(id: 3, pid: 20, isVisible: true)]
        #expect(WindowRules.toPutAway(windows, active: [1], frontPID: 20).isEmpty)
        #expect(WindowRules.toPutAway(windows, active: [], frontPID: 20) == [1])
        #expect(WindowRules.toPutAway(windows, active: [], frontPID: nil).sorted() == [1, 3])
    }

    @Test func onlyAnOrdinaryAppOfItsOwnIsHidden() {
        func hides(shares: Bool = false, own: Bool = false, bundle: String = "com.a", regular: Bool = true, pip: Bool = false) -> Bool {
            WindowRules.hidesApp(sharesAppWithActive: shares, isOwn: own, bundleID: bundle, isRegularApp: regular, showsPictureInPicture: { pip })
        }
        #expect(hides())
        #expect(!hides(shares: true))
        #expect(!hides(own: true))
        #expect(!hides(bundle: "com.apple.finder"))
        #expect(!hides(regular: false))
        #expect(!hides(pip: true))
    }

    @Test func theWindowListIsReadOnlyWhenItMatters() {
        var asked = false
        _ = WindowRules.hidesApp(sharesAppWithActive: true, isOwn: false, bundleID: "com.a", isRegularApp: true, showsPictureInPicture: { asked = true; return false })
        #expect(!asked)
    }
}
