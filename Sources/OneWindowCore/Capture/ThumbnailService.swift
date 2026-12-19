@preconcurrency import ScreenCaptureKit
import AppKit

/// What a sidebar tile shows.
enum ThumbnailContent {
    case image(CGImage)

    /// Value for `CALayer.contents`.
    var layerContents: Any {
        switch self { case .image(let i): i }
    }
}

/// Captures and caches window pictures: a small thumbnail per window for the sidebar, and a
/// large picture for a few recent windows, which the switch animation moves.
///
/// No live thumbnails: inactive windows are hidden or minimized, and many apps stop drawing then.
/// Capture is event-driven, never on a timer (the approach of eugene-tea/stage-manager): when a
/// window becomes active, when the pointer enters the sidebar (the active window, ahead of a
/// likely switch), when the pointer reaches a tile (that window), and at a switch only for a
/// picture older than `fresh`. The window server's capture (`WindowServerCapture`) works for
/// hidden and minimized windows too; ScreenCaptureKit is the fallback. Black frames (Safari
/// video while hidden) are discarded and the cached picture is kept.
@MainActor
final class ThumbnailService {
    private(set) var cache: [UInt32: ThumbnailContent] = [:]
    /// Called when a window's thumbnail changed.
    var onUpdate: ((UInt32) -> Void)?
    /// Longest side of a sidebar thumbnail, in pixels.
    var maxDimension = 320
    /// Longest side of a large picture (for the animation), in pixels.
    var largeDimension = 2000
    /// How many large pictures are kept (about 4 bytes × 2000 × 1400 each).
    var largeLimit = 8
    /// A picture younger than this is reused instead of captured again before a switch.
    static let fresh: TimeInterval = 2

    private var large: [UInt32: CGImage] = [:]
    private var capturedAt: [UInt32: Date] = [:]
    private var inFlight = Set<UInt32>()
    /// Pictures of grouped windows from before they were grouped, at their full size.
    private var ungrouped: [UInt32: (thumb: ThumbnailContent, large: CGImage?)] = [:]
    /// Windows showing such a picture again: not captured until they have been shown.
    private var waiting = Set<UInt32>()
    private var shareable: SCShareableContent?

    func largePicture(_ id: UInt32) -> CGImage? { large[id] }

    func age(_ id: UInt32) -> TimeInterval { capturedAt[id].map { Date().timeIntervalSince($0) } ?? .infinity }

    /// Captures `windowID` unless its picture is younger than `maxAge`.
    func refresh(_ windowID: UInt32, ifOlderThan maxAge: TimeInterval = 0) async {
        guard age(windowID) > maxAge, !waiting.contains(windowID), !inFlight.contains(windowID) else { return }
        if cache[windowID] != nil, Self.isCutOff(windowID) { return }
        inFlight.insert(windowID)
        defer { inFlight.remove(windowID) }
        let (big, thumb) = await Self.captureWindowServer(windowID, large: largeDimension, thumb: maxDimension)
        if cache[windowID] != nil, Self.isCutOff(windowID) { return }   // dragged meanwhile
        if let big, let thumb {
            guard FrameCheck.isUsable(thumb) else { return }   // black: keep what we had
            store(windowID, big: big, thumb: thumb)
            return
        }
        await snapshotSCK(windowID)
    }

    /// Whether the window reaches past the displays, which cuts its picture off there. So it is for a
    /// window dragged into the sidebar, until it is shown again: the old picture is better.
    private static func isCutOff(_ id: UInt32) -> Bool {
        // Not CGWindowListCopyWindowInfo(.optionIncludingWindow): it finds nothing for hidden windows.
        var ids: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: UInt(id))]
        guard let array = CFArrayCreate(nil, &ids, 1, nil),
              let info = (CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
        let displays = NSScreen.screens.map { ScreenGeometry.toAX($0.frame) }.reduce(CGRect.null) { $0.union($1) }
        return !displays.insetBy(dx: -2, dy: -2).contains(frame)
    }

    /// Kept for callers that just want a fresh still.
    func snapshot(_ windowID: UInt32) async { await refresh(windowID) }

    /// Call before a window is grouped.
    func willGroup(_ id: UInt32) {
        if let thumb = cache[id], !waiting.contains(id) { ungrouped[id] = (thumb, large[id]) }
    }

    /// A window dragged out of its group gets its picture from before. A new one can't be taken while it
    /// is hidden: the window server goes on with the half width, and browsers don't lay out the page.
    func didLeaveGroup(_ id: UInt32) {
        guard let old = ungrouped.removeValue(forKey: id) else { return }
        cache[id] = old.thumb
        large[id] = old.large
        waiting.insert(id)
        onUpdate?(id)
    }

    /// The window is shown: it can be captured again.
    func willShow(_ id: UInt32, grouped: Bool) {
        waiting.remove(id)
        if !grouped { ungrouped[id] = nil }
    }

    func forget(_ windowID: UInt32) {
        ungrouped[windowID] = nil; waiting.remove(windowID)
        cache[windowID] = nil; large[windowID] = nil; capturedAt[windowID] = nil
    }

    private func store(_ id: UInt32, big: CGImage?, thumb: CGImage) {
        cache[id] = .image(thumb)
        capturedAt[id] = Date()
        if let big {
            large[id] = big
            if large.count > largeLimit,
               let oldest = large.keys.min(by: { (capturedAt[$0] ?? .distantPast) < (capturedAt[$1] ?? .distantPast) }) {
                large[oldest] = nil
            }
        }
        onUpdate?(id)
    }

    /// Full-resolution capture off the main thread, scaled to a large and a thumbnail picture.
    nonisolated private static func captureWindowServer(_ id: UInt32, large: Int, thumb: Int) async -> (CGImage?, CGImage?) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let full = WindowServerCapture.capture(id) else { cont.resume(returning: (nil, nil)); return }
                let big = WindowServerCapture.scaled(full, maxDimension: large)
                cont.resume(returning: (big, WindowServerCapture.scaled(big, maxDimension: thumb)))
            }
        }
    }

    /// ScreenCaptureKit fallback: on-screen windows only.
    private func snapshotSCK(_ windowID: UInt32) async {
        guard let window = await scWindow(windowID) else { return }
        let cfg = SCStreamConfiguration()
        let scale = Double(largeDimension) / max(window.frame.width, window.frame.height, 1)
        cfg.width = max(2, Int(window.frame.width * min(scale, 2)))
        cfg.height = max(2, Int(window.frame.height * min(scale, 2)))
        cfg.showsCursor = false
        do {
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: cfg)
            let thumb = WindowServerCapture.scaled(image, maxDimension: maxDimension)
            guard FrameCheck.isUsable(thumb) else { return }
            store(windowID, big: image, thumb: thumb)
        } catch {
            // Off-screen windows (other Space, ordered out) can't be captured: keep the cached one.
        }
    }

    // MARK: SCK lookup

    private func scWindow(_ id: UInt32) async -> SCWindow? {
        if let w = shareable?.windows.first(where: { $0.windowID == id }) { return w }
        shareable = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        return shareable?.windows.first { $0.windowID == id }
    }
}
