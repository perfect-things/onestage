import CoreGraphics
import Darwin
import Foundation

/// The window server's own window capture, `SLSHWCaptureWindowList` (private SkyLight; the same
/// call eugene-tea/stage-manager, alt-tab-macos and WebKit use), loaded at run time.
///
/// Why: unlike ScreenCaptureKit it captures windows of **hidden apps and minimized windows**
/// (measured in `spikes/`, `hwcap` mode, macOS 27.3): fresh content for apps that keep drawing,
/// the last frame for apps that throttle, black for video (rejected by `FrameCheck`). It takes
/// about 20–60 ms a window, synchronously, so callers run it off the main thread.
///
/// One window per call (several ids come back as one combined image). If the symbol is missing
/// or three different windows come back with nothing, the route is switched off for this run
/// and `ThumbnailService` falls back to ScreenCaptureKit.
enum WindowServerCapture {
    private typealias FnMain = @convention(c) () -> Int32
    private typealias FnCapture = @convention(c) (Int32, UnsafePointer<UInt32>, UInt32, UInt32) -> Unmanaged<CFArray>?

    /// Best resolution (1 << 8) and the window's whole shape, not just its unobscured part (1 << 11).
    private static let options: UInt32 = (1 << 8) | (1 << 11)

    private static let functions: (cid: Int32, capture: FnCapture)? = {
        guard let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let main = dlsym(sky, "SLSMainConnectionID"),
              let capture = dlsym(sky, "SLSHWCaptureWindowList") else { return nil }
        return (unsafeBitCast(main, to: FnMain.self)(), unsafeBitCast(capture, to: FnCapture.self))
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var failures = Set<UInt32>()
    nonisolated(unsafe) private static var disabled = false

    static var isAvailable: Bool {
        lock.lock(); defer { lock.unlock() }
        return functions != nil && !disabled
    }

    /// The window's picture at full resolution, or nil. Call off the main thread.
    static func capture(_ windowID: UInt32) -> CGImage? {
        guard isAvailable, let fn = functions else { return nil }
        var wid = windowID
        let image = (fn.capture(fn.cid, &wid, 1, options)?.takeRetainedValue() as? [CGImage])?.first
        lock.lock(); defer { lock.unlock() }
        if let image, image.width > 1, image.height > 1 {
            failures.removeAll()
            return image
        }
        failures.insert(windowID)
        if failures.count >= 3 { disabled = true }
        return nil
    }

    /// `image` scaled so its longest side is at most `maxDimension` pixels (unchanged if smaller).
    static func scaled(_ image: CGImage, maxDimension: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxDimension else { return image }
        let scale = Double(maxDimension) / Double(longest)
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }
}
