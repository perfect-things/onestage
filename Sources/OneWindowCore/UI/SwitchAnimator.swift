import AppKit
import QuartzCore

/// Plays a switch with pictures, like Apple's Stage Manager (and eugene-tea/stage-manager): the
/// outgoing window's picture shrinks into its sidebar tile while the incoming window's picture
/// grows from its tile into the content area. The real windows change underneath at once; the
/// overlay is removed when the pictures land exactly on the real window's frame.
///
/// The overlay is a borderless, click-through panel above everything (including the sidebar),
/// covering the primary display. Rects are in AX coordinates (top-left origin), matched by a
/// flipped layer tree.
@MainActor
final class SwitchAnimator {
    struct Flight {
        let image: CGImage
        let from: CGRect
        let to: CGRect
        /// Corner radius of the picture at the start and end (a tile's thumbnail has rounded
        /// corners; a full-size window's come from its own transparent corners: 0).
        var fromRadius: CGFloat = 0
        var toRadius: CGFloat = 0
        /// Shadow opacity at the start and end (tiles have none).
        var fromShadow: Float = 0.35
        var toShadow: Float = 0.35
    }

    private let panel: NSPanel
    private let root = CALayer()
    /// Changes with every `play`, so a delayed `clear()` can tell whether its pictures are still the ones shown.
    private(set) var generation = 0

    init() {
        panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        let view = NSView()
        view.wantsLayer = true
        view.layer = root
        panel.contentView = view
    }

    /// Apple's Stage Manager spring, as measured by eugene-tea/stage-manager: stiffness 289,
    /// damping 34, mass 1 (critically damped, 99 % there in about 390 ms). `speed` scales it.
    static func spring(speed: Double) -> (stiffness: Double, damping: Double) {
        let s = max(speed, 0.1)
        return (289 * s * s, 34 * s)   // keeps it critically damped at every speed
    }

    /// When to show the real window under its picture, and when to drop the pictures, in seconds
    /// after the start. A critically damped spring's remaining distance is (1 + ωt)·e^(−ωt) with
    /// ω = √stiffness: 0.5 % left at ωt ≈ 7.4 (a few points on a window-sized move: the real
    /// window has time to draw), under 0.02 % at ωt ≈ 10.5 (below a pixel: no snap).
    static func handover(speed: Double) -> (show: Double, done: Double) {
        let omega = spring(speed: speed).stiffness.squareRoot()
        return (7.4 / omega, 10.5 / omega)
    }

    /// Shows the pictures at their start frames now (so they cover the windows before those
    /// change), springs them to their end frames, then calls `done`; they stay until `clear()`.
    /// - Returns: how long the motion takes to settle, in seconds.
    @discardableResult
    func play(_ flights: [Flight], speed: Double, done: @escaping () -> Void) -> Double {
        generation += 1
        let gen = generation
        guard let screen = ScreenGeometry.primary else { done(); return 0 }
        panel.setFrame(screen.frame, display: false)
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        // Flights are in AX screen coordinates (top-left origin, y down). The root layer is the
        // view's backing layer, whose flipping AppKit manages (an `isGeometryFlipped = true` set
        // here was silently undone, mirroring every rect vertically). So convert explicitly into
        // the unflipped layer space (bottom-left origin), relative to where the panel really is.
        perfLog.debug("overlay panel at \(String(describing: ScreenGeometry.toAX(self.panel.frame)), privacy: .public); root flipped=\(self.root.isGeometryFlipped)")
        root.isGeometryFlipped = false
        let panelAX = ScreenGeometry.toAX(panel.frame)
        func toLayer(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX - panelAX.minX, y: panelAX.maxY - r.maxY, width: r.width, height: r.height)
        }
        let flights = flights.map {
            Flight(image: $0.image, from: toLayer($0.from), to: toLayer($0.to), fromRadius: $0.fromRadius,
                   toRadius: $0.toRadius, fromShadow: $0.fromShadow, toShadow: $0.toShadow)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let layers = flights.map { f -> CALayer in
            // The shadow lives on a container; the picture inside is clipped to rounded corners.
            let container = CALayer()
            container.frame = f.from
            container.shadowColor = NSColor.black.cgColor
            container.shadowOpacity = f.fromShadow
            container.shadowRadius = 18
            container.shadowOffset = CGSize(width: 0, height: 8)
            let picture = CALayer()
            picture.contents = f.image
            picture.contentsGravity = .resize
            picture.frame = container.bounds
            picture.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            picture.cornerRadius = f.fromRadius
            picture.masksToBounds = true
            container.addSublayer(picture)
            root.addSublayer(container)
            return container
        }
        CATransaction.commit()
        panel.orderFrontRegardless()
        // Make sure the start frame is on screen before the real windows move underneath.
        CATransaction.flush()

        let (stiffness, damping) = Self.spring(speed: speed)
        var settle = 0.0
        CATransaction.begin()
        // The pictures stay at their end frames until the caller swaps them for the real tile
        // and window (`clear()`) in one go: clearing here, when Core Animation calls the spring
        // done, left the tile's slot empty for a moment before the tile appeared.
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen else { return }
                done()
            }
        }
        for (layer, f) in zip(layers, flights) {
            func spring(_ key: String, _ from: Any, _ to: Any) -> CASpringAnimation {
                let a = CASpringAnimation(keyPath: key)
                a.stiffness = stiffness; a.damping = damping; a.mass = 1
                a.fromValue = from; a.toValue = to
                a.duration = a.settlingDuration
                settle = max(settle, a.duration)
                return a
            }
            CATransaction.setDisableActions(true)
            layer.frame = f.to
            layer.sublayers?.first?.frame = CGRect(origin: .zero, size: f.to.size)
            layer.add(spring("position", NSValue(point: CGPoint(x: f.from.midX, y: f.from.midY)),
                             NSValue(point: CGPoint(x: f.to.midX, y: f.to.midY))), forKey: "position")
            let fromBounds = NSValue(rect: CGRect(origin: .zero, size: f.from.size))
            let toBounds = NSValue(rect: CGRect(origin: .zero, size: f.to.size))
            layer.add(spring("bounds", fromBounds, toBounds), forKey: "bounds")
            layer.shadowOpacity = f.toShadow
            layer.add(spring("shadowOpacity", NSNumber(value: f.fromShadow), NSNumber(value: f.toShadow)), forKey: "shadowOpacity")
            if let picture = layer.sublayers?.first {
                picture.cornerRadius = f.toRadius
                picture.add(spring("cornerRadius", NSNumber(value: Double(f.fromRadius)), NSNumber(value: Double(f.toRadius))), forKey: "cornerRadius")
                picture.add(spring("bounds", fromBounds, toBounds), forKey: "bounds")
                picture.add(spring("position", NSValue(point: CGPoint(x: f.from.width / 2, y: f.from.height / 2)),
                                   NSValue(point: CGPoint(x: f.to.width / 2, y: f.to.height / 2))), forKey: "position")
            }
        }
        CATransaction.commit()
        return settle
    }

    /// Removes the overlay immediately (a new switch interrupts the current one).
    func clear() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        CATransaction.commit()
        panel.orderOut(nil)
    }
}

/// Full-screen overlay: may cover the menu bar (AppKit would otherwise push it below it).
private final class OverlayPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
