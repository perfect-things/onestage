@preconcurrency import ScreenCaptureKit
import CoreMedia
import AppKit

/// What a sidebar tile shows: a still image or a live IOSurface from a stream.
enum ThumbnailContent {
    case image(CGImage)
    case surface(IOSurface)

    /// Value for `CALayer.contents`.
    var layerContents: Any {
        switch self { case .image(let i): i; case .surface(let s): s }
    }
}

/// Captures and caches window thumbnails.
///
/// Default mode (`.hoverRefresh`): a still taken when a window is deactivated (while it is still
/// visible) and shortly after it becomes active, refreshed once when the pointer enters its tile.
/// A covered window may come back frozen or black (Safari video); black frames are discarded and
/// the cached still is kept. Live modes run one `SCStream` per *visible* tile at 2 or 10 fps
/// (measured cost: spikes/FINDINGS.md §3).
@MainActor
final class ThumbnailService {
    private(set) var cache: [UInt32: ThumbnailContent] = [:]
    /// Called when a window's thumbnail changed.
    var onUpdate: ((UInt32) -> Void)?
    /// Longest side of a captured thumbnail, in pixels.
    var maxDimension = 320

    private var shareable: SCShareableContent?
    private var streams: [UInt32: LiveStream] = [:]

    // MARK: Stills

    /// Takes a still of `windowID` and caches it unless it is (near-)black.
    func snapshot(_ windowID: UInt32) async {
        guard let window = await scWindow(windowID) else { return }
        let cfg = SCStreamConfiguration()
        let scale = Double(maxDimension) / max(window.frame.width, window.frame.height, 1)
        cfg.width = max(2, Int(window.frame.width * scale))
        cfg.height = max(2, Int(window.frame.height * scale))
        cfg.showsCursor = false
        do {
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: cfg)
            guard FrameCheck.isUsable(image) else { return }
            cache[windowID] = .image(image)
            onUpdate?(windowID)
        } catch {
            // Off-screen windows (other Space, ordered out) can't be captured: keep the cached one.
        }
    }

    func forget(_ windowID: UInt32) {
        cache[windowID] = nil
        stopLive(windowID)
    }

    // MARK: Live

    /// Runs live streams for exactly `windowIDs` at `fps`; stops all others. `fps == nil` stops all.
    func setLive(_ windowIDs: Set<UInt32>, fps: Int?) async {
        for id in streams.keys where fps == nil || !windowIDs.contains(id) || streams[id]?.fps != fps { stopLive(id) }
        guard let fps else { return }
        for id in windowIDs where streams[id] == nil {
            guard let window = await scWindow(id) else { continue }
            let stream = LiveStream(window: window, fps: fps, maxDimension: maxDimension) { [weak self] surface in
                self?.cache[id] = .surface(surface)
                self?.onUpdate?(id)
            }
            streams[id] = stream
            try? await stream.start()
        }
    }

    private func stopLive(_ id: UInt32) {
        guard let s = streams.removeValue(forKey: id) else { return }
        Task { await s.stop() }
    }

    // MARK: SCK lookup

    private func scWindow(_ id: UInt32) async -> SCWindow? {
        if let w = shareable?.windows.first(where: { $0.windowID == id }) { return w }
        shareable = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        return shareable?.windows.first { $0.windowID == id }
    }
}

/// One live `SCStream` for one window; hands each new frame's IOSurface to the main actor.
private final class LiveStream: NSObject, SCStreamOutput, @unchecked Sendable {
    let fps: Int
    private let window: SCWindow
    private let maxDimension: Int
    private let onFrame: @MainActor (IOSurface) -> Void
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "onewindow.capture")

    init(window: SCWindow, fps: Int, maxDimension: Int, onFrame: @escaping @MainActor (IOSurface) -> Void) {
        self.window = window; self.fps = fps; self.maxDimension = maxDimension; self.onFrame = onFrame
    }

    func start() async throws {
        let cfg = SCStreamConfiguration()
        let scale = Double(maxDimension) / max(window.frame.width, window.frame.height, 1)
        cfg.width = max(2, Int(window.frame.width * scale))
        cfg.height = max(2, Int(window.frame.height * scale))
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        cfg.queueDepth = 3
        cfg.showsCursor = false
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: cfg, delegate: nil)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    func stop() async { try? await stream?.stopCapture(); stream = nil }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb),
              let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
        let onFrame = self.onFrame
        nonisolated(unsafe) let s = surface
        DispatchQueue.main.async { MainActor.assumeIsolated { onFrame(s) } }
    }
}
