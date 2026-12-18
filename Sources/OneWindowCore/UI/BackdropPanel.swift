import AppKit

/// Fills the content area directly below the active window when that window doesn't cover it
/// (a fixed-size tool window), so the inactive windows stacked behind stay hidden.
/// Verified in the spike: a panel ordered `.below` another app's window lands right under it
/// and keeps that place when the app is activated.
@MainActor
final class BackdropPanel {
    private let panel: NSPanel

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .normal
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.ignoresCycle, .fullScreenNone]
        let glass = NSGlassEffectView()
        glass.cornerRadius = 18
        panel.contentView = glass
    }

    /// Shows the backdrop over `frame` (AX coordinates) directly below window `windowID`.
    func show(frame: CGRect, below windowID: UInt32) {
        panel.setFrame(ScreenGeometry.toAppKit(frame), display: true)
        panel.order(.below, relativeTo: Int(windowID))
    }

    func hide() { panel.orderOut(nil) }
}
