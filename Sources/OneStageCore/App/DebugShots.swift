import Foundation
import ImageIO
import ScreenCaptureKit

/// Development only: full-display screenshots at moments after a debug-triggered switch.
@MainActor enum DebugShots {
    static func schedule(into dir: String, at times: [Double]) {
        let start = Date()
        for t in times {
            Task {
                try? await Task.sleep(for: .milliseconds(Int(t * 1000)))
                guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                      let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { return }
                let cfg = SCStreamConfiguration()
                cfg.width = display.width; cfg.height = display.height; cfg.showsCursor = false
                guard let image = try? await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg) else { return }
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let url = URL(fileURLWithPath: dir).appendingPathComponent(String(format: "shot-%04d.png", ms))
                guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
                CGImageDestinationAddImage(dest, image, nil)
                CGImageDestinationFinalize(dest)
            }
        }
    }
}
