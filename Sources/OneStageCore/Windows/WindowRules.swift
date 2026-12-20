import CoreGraphics
import Foundation

/// The window manager's decisions, as pure functions of plain facts, so they can be tested.
enum WindowRules {
    /// Frames within 2 pt count as the same: some windows settle a point off (Finder takes 1009 of 1010).
    static func nearlyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    /// What to do with an active window found at `live` when it belongs at `target`.
    enum FrameVerdict: Equatable {
        /// Where it belongs (or close enough).
        case settled
        /// Put it back, and look again after the delay.
        case correct(checkAgainIn: TimeInterval)
        /// Still too wide for its half after every check: it can't be part of a pair.
        case tooWideForPair(width: CGFloat)
        /// It doesn't take the frame; leave it where it is.
        case giveUp
    }

    /// `check` counts the corrections made so far; `delays` are the waits before each re-check.
    static func frameVerdict(live: CGRect, target: CGRect, check: Int, delays: [TimeInterval],
                             inPair: Bool, widthSlack: CGFloat) -> FrameVerdict {
        if nearlyEqual(live, target) { return .settled }
        guard check < delays.count else {
            return inPair && live.width > target.width + widthSlack ? .tooWideForPair(width: live.width) : .giveUp
        }
        return .correct(checkAgainIn: delays[check])
    }

    struct Listed: Equatable {
        let id: UInt32
        let pid: pid_t
        let isVisible: Bool
    }

    /// The visible windows a full relayout puts away: everything not in the main area, except the
    /// frontmost app's windows when that isn't an active window's app. A new window (or OneStage's
    /// Settings) is listed by a rescan before its focus notice arrives, and putting it away then
    /// would hide the window the user just opened.
    static func toPutAway(_ windows: [Listed], active: [UInt32], frontPID: pid_t?) -> [UInt32] {
        let activePIDs = Set(windows.filter { active.contains($0.id) }.map(\.pid))
        return windows.filter { w in
            guard !active.contains(w.id), w.isVisible else { return false }
            if let frontPID, w.pid == frontPID, !activePIDs.contains(frontPID) { return false }
            return true
        }.map(\.id)
    }

    /// Whether a window is put away by hiding its whole app (instant) rather than on its own
    /// (minimized, or ordered out for OneStage's own). Not when another active window shares the
    /// app, nor for OneStage itself, nor Finder (it owns the Desktop; stage-manager learned the
    /// same), nor menu-bar apps (macOS ignores hide() for them), nor an app showing a
    /// picture-in-picture video (browsers own theirs: it would go too). `showsPictureInPicture`
    /// reads the window list, so it is asked last.
    static func hidesApp(sharesAppWithActive: Bool, isOwn: Bool, bundleID: String?, isRegularApp: Bool,
                         showsPictureInPicture: () -> Bool) -> Bool {
        !sharesAppWithActive && !isOwn && bundleID != "com.apple.finder" && isRegularApp && !showsPictureInPicture()
    }
}
