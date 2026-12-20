import Foundation

/// The waits the window manager relies on, in one place. Each was measured or tuned by hand
/// (see CLAUDE.md); change one only after trying it in the app.
enum Timings {
    /// After a click, the previous app still posts focus notices; they count as leftovers this
    /// long, plus the switch animation's duration (`graceLeft`).
    static let clickGrace: Duration = .milliseconds(700)
    /// A window just shown may still read as missing or hidden for this long (its app hasn't
    /// caught up); a disappearance is judged after it (`windowsChanged`, `dissolveBrokenPairs`).
    static let justShown: TimeInterval = 1.6
    /// An app launched this recently wins against the clicked window (`justLaunched`).
    static let justLaunched: TimeInterval = 3
    /// Re-checks of the active window's frame after a correction; Electron apps resize late
    /// (`reconcile`).
    static let frameChecks: [TimeInterval] = [0.2, 0.3, 0.4, 0.5, 0.6]
    /// A new picture of an active window once it has settled (`finishSwitch`, `refreshPictureSoon`).
    static let settledPicture: TimeInterval = 0.6
    /// Un-minimizing a same-app partner takes the focus a moment later; it is given back at these
    /// times (`keepFocus`).
    static let partnerFocus: [TimeInterval] = [0.15, 0.4]
    /// How long to wait for the clicked window's app to become frontmost before putting the
    /// outgoing one away (`waitUntilFrontmost`).
    static let frontmostWait: Duration = .milliseconds(600)
    /// Things settle after a wake before the active window is re-placed (`woke`).
    static let afterWake: TimeInterval = 1
}
