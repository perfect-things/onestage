import AppKit

/// Which apps show a picture-in-picture video now. Read from the window list once per run-loop
/// turn: a relayout or a switch puts several windows away in one go, and each asks.
@MainActor
enum PictureInPicture {
    private static var cached: Set<pid_t>?

    static func pids() -> Set<pid_t> {
        if let cached { return cached }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let found = Set(list.compactMap { w -> pid_t? in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, let layer = w[kCGWindowLayer as String] as? Int,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  WindowFilter.isPictureInPicture(layer: layer, size: frame.size, alpha: w[kCGWindowAlpha as String] as? Double ?? 1)
            else { return nil }
            return pid
        })
        cached = found
        DispatchQueue.main.async { MainActor.assumeIsolated { cached = nil } }
        return found
    }
}
