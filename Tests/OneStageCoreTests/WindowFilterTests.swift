import CoreGraphics
import Testing
@testable import OneStageCore

@Suite struct WindowFilterTests {
    func c(subrole: String? = "AXStandardWindow", minimized: Bool = false, regular: Bool = true, hidden: Bool = false,
           onScreen: Bool = true, size: CGSize? = CGSize(width: 800, height: 600), layer: Int? = 0) -> WindowFilter.Candidate {
        .init(subrole: subrole, minimized: minimized, appIsRegular: regular, appHidden: hidden,
              onScreen: onScreen, size: size, layer: layer)
    }

    @Test func standardWindowOfDockApp() { #expect(WindowFilter.accepts(c())) }

    @Test func missingSubroleCountsWhenPlausiblySized() {
        #expect(WindowFilter.accepts(c(subrole: nil, size: CGSize(width: 800, height: 600))))
        #expect(!WindowFilter.accepts(c(subrole: nil, size: CGSize(width: 180, height: 600))))
        #expect(!WindowFilter.accepts(c(subrole: nil, size: nil)))
    }

    @Test func finderRenameFieldIsNoWindow() {
        // Finder's field editor while renaming: its own window, no subrole, about 80×18.
        #expect(!WindowFilter.accepts(c(subrole: nil, size: CGSize(width: 82, height: 18))))
        #expect(!WindowFilter.accepts(c(size: CGSize(width: 82, height: 18))))
    }

    @Test func dialogsPanelsAndSheetsAreNotWindows() {
        for s in ["AXDialog", "AXFloatingWindow", "AXSystemDialog", "AXSystemFloatingWindow", "AXUnknown"] {
            #expect(!WindowFilter.accepts(c(subrole: s)), "\(s)")
        }
    }

    @Test func minimizedAndHiddenAreKept() {
        #expect(WindowFilter.accepts(c(minimized: true, onScreen: false)))
        #expect(WindowFilter.accepts(c(hidden: true, onScreen: false)))
    }

    @Test func menuBarAppSettingsWindowIsKept() {
        #expect(WindowFilter.accepts(c(regular: false, size: CGSize(width: 700, height: 500))))
    }

    @Test func menuBarAppScratchWindowsAreRejected() {
        // Closed but kept alive: neither on screen nor minimized.
        #expect(!WindowFilter.accepts(c(regular: false, onScreen: false)))
        // HUD / icon cache sized.
        #expect(!WindowFilter.accepts(c(regular: false, size: CGSize(width: 64, height: 64))))
    }

    @Test func menuBarAppMinimizedWindowIsKept() {
        #expect(WindowFilter.accepts(c(minimized: true, regular: false, onScreen: false)))
    }

    @Test func hiddenAppWindowReportedAsDialogIsKept() {
        // Measured: Ticker's normal window reports AXDialog while Ticker is hidden.
        #expect(WindowFilter.accepts(c(subrole: "AXDialog", hidden: true, onScreen: false, size: CGSize(width: 1372, height: 994))))
    }

    @Test func minimizedWindowReportedAsDialogIsKept() {
        // Measured: a minimized Finder window reports AXDialog.
        #expect(WindowFilter.accepts(c(subrole: "AXDialog", minimized: true, onScreen: false, size: CGSize(width: 1416, height: 1009))))
    }

    @Test func hiddenAppTinyWindowIsRejected() {
        #expect(!WindowFilter.accepts(c(subrole: "AXDialog", hidden: true, onScreen: false, size: CGSize(width: 100, height: 60))))
    }

    @Test func fullScreenShimsAreRejected() {
        #expect(!WindowFilter.accepts(c(layer: 3)))
    }

    @Test func unknownLayerIsNotHeldAgainstTheWindow() {
        #expect(WindowFilter.accepts(c(layer: nil)))
    }

    @Test func pictureInPictureIsABigVisibleFloatingWindow() {
        let video = CGSize(width: 617, height: 347)   // Cra's
        #expect(WindowFilter.isPictureInPicture(layer: 3, size: video, alpha: 1))
        #expect(!WindowFilter.isPictureInPicture(layer: 0, size: video, alpha: 1))     // a normal window
        #expect(!WindowFilter.isPictureInPicture(layer: 103, size: video, alpha: 1))   // a tooltip's level
        #expect(!WindowFilter.isPictureInPicture(layer: 3, size: video, alpha: 0))
        #expect(!WindowFilter.isPictureInPicture(layer: 3, size: CGSize(width: 95, height: 21), alpha: 1))
    }

    @Test func windowsOpenOnOtherSpaces() {
        let size = CGSize(width: 900, height: 700)
        func elsewhere(_ spaces: Set<UInt64>?, current: Set<UInt64>? = [3], layer: Int = 0, size: CGSize = size) -> Bool {
            WindowFilter.isOpenElsewhere(layer: layer, size: size, spaces: spaces, current: current)
        }
        #expect(elsewhere([5]))
        #expect(!elsewhere([3]))          // the Space showing: AX lists those
        #expect(!elsewhere([]))           // closed, kept by its app
        #expect(elsewhere(nil))           // unknown: assume it is open
        #expect(elsewhere([3], current: nil))
        #expect(!elsewhere([5], layer: 3))
        #expect(!elsewhere([5], size: CGSize(width: 500, height: 30)))
    }
}
