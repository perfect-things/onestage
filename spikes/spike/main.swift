// OneWindow spike: permissions, window enumeration, live thumbnails, hide-method test.
// Launch with `open` (not directly) so TCC attributes permissions to this bundle:
//   open -n OneWindowSpike.app --args --mode perm --log /abs/path/log.txt
// Modes: perm | permprompt | list | thumbs | hidetest
import AppKit
import ApplicationServices
import CoreMedia
import ScreenCaptureKit
import ImageIO

// MARK: - args & logging
let args = CommandLine.arguments
func arg(_ k: String) -> String? { args.firstIndex(of: k).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
func argInt(_ k: String, _ d: Int) -> Int { arg(k).flatMap(Int.init) ?? d }
let logPath = arg("--log") ?? "/tmp/onewindow-spike.log"
let mode = arg("--mode") ?? "perm"
let tickerBundle = "com.onewindow.ticker"

let logLock = NSLock()
func log(_ s: String) {
    logLock.lock(); defer { logLock.unlock() }
    let line = String(format: "%.3f ", Date().timeIntervalSince1970) + s + "\n"
    if let h = FileHandle(forWritingAtPath: logPath) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        FileManager.default.createFile(atPath: logPath, contents: line.data(using: .utf8))
    }
}
func finish(_ code: Int32 = 0) -> Never { log("EXIT \(code)"); exit(code) }

// MARK: - permissions
func axCheck(prompt: Bool, targets: Any?) -> Bool {
    var o: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt]
    if let t = targets { o[kAXTrustedCheckOptionTargetBundleIdentifier as String] = t }
    return AXIsProcessTrustedWithOptions(o as CFDictionary)
}
func runningRegularApps() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
}
func logPermissions(_ tag: String) {
    log("[\(tag)] AXIsProcessTrusted=\(AXIsProcessTrusted()) allApps=\(axCheck(prompt: false, targets: kAXTrustedCheckTargetAllApplications)) screenCapture=\(CGPreflightScreenCaptureAccess())")
    for a in runningRegularApps() {
        let id = a.bundleIdentifier!
        log("[\(tag)]   target \(id) allowed=\(axCheck(prompt: false, targets: id))")
    }
}

// MARK: - AX helpers
func axWindows(pid: pid_t) -> (AXError, [AXUIElement]) {
    var v: CFTypeRef?
    let e = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &v)
    return (e, (v as? [AXUIElement]) ?? [])
}
func axGet<T>(_ el: AXUIElement, _ attr: String) -> T? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
    return v as? T
}
func axPoint(_ el: AXUIElement) -> CGPoint? {
    guard let v: AXValue = axGet(el, kAXPositionAttribute) else { return nil }
    var p = CGPoint.zero; AXValueGetValue(v, .cgPoint, &p); return p
}
func axSize(_ el: AXUIElement) -> CGSize? {
    guard let v: AXValue = axGet(el, kAXSizeAttribute) else { return nil }
    var s = CGSize.zero; AXValueGetValue(v, .cgSize, &s); return s
}
@discardableResult func axSetPoint(_ el: AXUIElement, _ p: CGPoint) -> AXError {
    var p = p; return AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
}
@discardableResult func axSetSize(_ el: AXUIElement, _ s: CGSize) -> AXError {
    var s = s; return AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
}
@discardableResult func axSetBool(_ el: AXUIElement, _ attr: String, _ b: Bool) -> AXError {
    AXUIElementSetAttributeValue(el, attr as CFString, b as CFBoolean)
}

// MARK: - capture
final class Thumb: NSObject, SCStreamOutput, SCStreamDelegate {
    let window: SCWindow
    let layer = CALayer()
    var stream: SCStream?
    var frames = 0          // complete frames
    var idle = 0            // idle status buffers
    var distinct = 0        // complete frames whose sampled pixels differ from the previous frame
    private var lastHash: UInt64 = 0
    var lastSize = CGSize.zero
    private let lock = NSLock()
    init(_ w: SCWindow) { window = w }

    func start(maxDim: Int, fps: Int) async throws {
        let f = SCContentFilter(desktopIndependentWindow: window)
        let c = SCStreamConfiguration()
        let scale = Double(maxDim) / max(window.frame.width, window.frame.height)
        c.width = max(2, Int(window.frame.width * scale)); c.height = max(2, Int(window.frame.height * scale))
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        c.queueDepth = 3
        c.showsCursor = false
        c.pixelFormat = kCVPixelFormatType_32BGRA
        let s = SCStream(filter: f, configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "cap.\(window.windowID)"))
        try await s.startCapture()
        stream = s
    }
    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of t: SCStreamOutputType) {
        guard let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int, let st = SCFrameStatus(rawValue: raw) else { return }
        lock.lock(); defer { lock.unlock() }
        guard st == .complete else { if st == .idle { idle += 1 }; return }
        frames += 1
        guard let pb = CMSampleBufferGetImageBuffer(sb), let surf = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
        lastSize = CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let bpr = CVPixelBufferGetBytesPerRow(pb), w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
            var hsh: UInt64 = 1469598103934665603
            for (fx, fy) in [(0.5, 0.5), (0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75), (0.1, 0.5), (0.9, 0.5), (0.5, 0.9)] {
                let px = base.advanced(by: Int(Double(h - 1) * fy) * bpr + Int(Double(w - 1) * fx) * 4).assumingMemoryBound(to: UInt32.self).pointee
                hsh = (hsh ^ UInt64(px)) &* 1099511628211
            }
            if hsh != lastHash { distinct += 1; lastHash = hsh }
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        DispatchQueue.main.async {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.layer.contents = surf
            CATransaction.commit()
        }
    }
    func stream(_ s: SCStream, didStopWithError e: Error) { log("stream \(window.windowID) stopped: \(e)") }
    func take() -> Int { lock.lock(); defer { lock.unlock() }; let f = frames; frames = 0; distinct = 0; idle = 0; return f }
    func take3() -> (Int, Int, Int) { lock.lock(); defer { lock.unlock() }; let r = (frames, distinct, idle); frames = 0; distinct = 0; idle = 0; return r }
}

func shareable() async throws -> SCShareableContent {
    try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
}
func isNormal(_ w: SCWindow) -> Bool {
    w.windowLayer == 0 && w.frame.width >= 200 && w.frame.height >= 150
        && w.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier
}

func makePanel(_ thumbs: [Thumb], cell: CGFloat) -> NSPanel {
    let cols = max(1, Int(ceil(sqrt(Double(thumbs.count)))))
    let rows = Int(ceil(Double(thumbs.count) / Double(cols)))
    let p = NSPanel(contentRect: NSRect(x: 40, y: 40, width: CGFloat(cols) * cell, height: CGFloat(rows) * cell * 0.7),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.level = .floating; p.isOpaque = false; p.backgroundColor = NSColor.black.withAlphaComponent(0.6)
    let root = NSView(frame: p.contentLayoutRect); root.wantsLayer = true; p.contentView = root
    for (i, t) in thumbs.enumerated() {
        t.layer.frame = CGRect(x: CGFloat(i % cols) * cell + 4, y: CGFloat(i / cols) * cell * 0.7 + 4, width: cell - 8, height: cell * 0.7 - 8)
        t.layer.contentsGravity = .resizeAspect
        root.layer!.addSublayer(t.layer)
    }
    p.orderFrontRegardless()
    return p
}


// MARK: - snapshot + fingerprint helpers
func snapshot(_ w: SCWindow, width: Int = 240) async -> (CGImage?, String) {
    let cfg = SCStreamConfiguration(); cfg.width = width; cfg.height = max(2, Int(Double(width) * w.frame.height / max(w.frame.width, 1)))
    let t0 = Date()
    do {
        let img = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg)
        return (img, String(format: "ok %dx%d in %.0fms", img.width, img.height, Date().timeIntervalSince(t0) * 1000))
    } catch { return (nil, "failed: \(error.localizedDescription)") }
}
func fingerprint(_ img: CGImage) -> (hash: UInt64, mean: Double, variance: Double) {
    let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: 16, height: 16))
    let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
    var h: UInt64 = 1469598103934665603; var lum: [Double] = []
    for i in 0..<256 { lum.append(Double(px[i*4]) + Double(px[i*4+1]) + Double(px[i*4+2])); for k in 0..<3 { h = (h ^ UInt64(px[i*4+k])) &* 1099511628211 } }
    let m = lum.reduce(0, +) / 256
    return (h, m, lum.map { ($0 - m) * ($0 - m) }.reduce(0, +) / 256)
}

// MARK: - modes
func modeList() async throws {
    var normal: [SCWindow] = []
    do {
        let c = try await shareable()
        normal = c.windows.filter { $0.windowLayer == 0 }
        log("SCK windows total=\(c.windows.count) displays=\(c.displays.count)")
    } catch { log("SCK unavailable: \(error)") }
    log("SCK layer0=\(normal.count) onScreen=\(normal.filter(\.isOnScreen).count)")
    for w in normal {
        log("  SCK id=\(w.windowID) app=\(w.owningApplication?.bundleIdentifier ?? "?") onScreen=\(w.isOnScreen) active=\(w.isActive) frame=\(w.frame) title=\(w.title ?? "")")
    }
    // AX view of the same apps: AX usually only sees windows on the current Space
    for a in runningRegularApps() {
        let t0 = Date()
        let (err, ws) = axWindows(pid: a.processIdentifier)
        let ms = Date().timeIntervalSince(t0) * 1000
        let sckCount = normal.filter { $0.owningApplication?.processID == a.processIdentifier }.count
        log("  AX \(a.bundleIdentifier!) advisoryAllowed=\(axCheck(prompt: false, targets: a.bundleIdentifier!)) err=\(err.rawValue) axWindows=\(ws.count) sckWindows=\(sckCount) (\(String(format: "%.1f", ms))ms)")
        for w in ws {
            let fs: Bool? = axGet(w, "AXFullScreen"); let mn: Bool? = axGet(w, kAXMinimizedAttribute)
            let title: String? = axGet(w, kAXTitleAttribute)
            log("     win title=\(title ?? "") fullscreen=\(fs.map(String.init) ?? "nil") minimized=\(mn.map(String.init) ?? "nil") pos=\(axPoint(w).map { "\($0)" } ?? "nil")")
        }
    }
}

func modeThumbs() async throws {
    let n = argInt("--n", 10), fps = argInt("--fps", 10), dur = argInt("--dur", 30), size = argInt("--size", 240)
    let onlyTicker = args.contains("--ticker")
    let c = try await shareable()
    let only = onlyTicker ? tickerBundle : arg("--bundle")
    let picked = Array(c.windows.filter { isNormal($0) && (only == nil || $0.owningApplication?.bundleIdentifier == only) && ($0.title ?? "") != "" }.prefix(n))
    log("thumbs: n=\(picked.count) fps=\(fps) size=\(size) dur=\(dur)s ticker=\(onlyTicker) pid=\(getpid())")
    for (i, w) in picked.enumerated() { log("  [\(i)] \(w.owningApplication?.bundleIdentifier ?? "?") appHidden=\(NSRunningApplication(processIdentifier: w.owningApplication?.processID ?? 0)?.isHidden ?? false) onScreen=\(w.isOnScreen) '\(w.title ?? "")' \(Int(w.frame.width))x\(Int(w.frame.height))") }
    let thumbs = picked.map(Thumb.init)
    let t0 = Date()
    for t in thumbs { try await t.start(maxDim: size, fps: fps) }
    log("started \(thumbs.count) streams in \(Int(Date().timeIntervalSince(t0) * 1000))ms")
    let panel = await MainActor.run { makePanel(thumbs, cell: 200) }
    _ = panel
    let step = 5
    for i in stride(from: step, through: dur, by: step) {
        try await Task.sleep(nanoseconds: UInt64(step) * 1_000_000_000)
        let c3 = thumbs.map { $0.take3() }
        let total = c3.map(\.0).reduce(0, +)
        log("t=\(i)s fps_total=\(String(format: "%.1f", Double(total) / Double(step))) delivered/distinct/idle per window (fps)=\(c3.map { String(format: "%.1f/%.1f/%.1f", Double($0.0) / Double(step), Double($0.1) / Double(step), Double($0.2) / Double(step)) }.joined(separator: " "))")
    }
    var ru = rusage(); getrusage(RUSAGE_SELF, &ru)
    let cpu = Double(ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) + Double(ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6
    log("self: cpu_seconds=\(String(format: "%.2f", cpu)) maxrss_MB=\(ru.ru_maxrss / 1024 / 1024)")
    for t in thumbs { try? await t.stream?.stopCapture() }
}

func modeHideTest() async throws {
    let phase = Double(argInt("--phase", 4))
    let c = try await shareable()
    let target = arg("--bundle") ?? tickerBundle
    guard let w = c.windows.first(where: { $0.owningApplication?.bundleIdentifier == target && isNormal($0) && $0.isOnScreen }),
          let app = NSRunningApplication(processIdentifier: w.owningApplication!.processID) else {
        log("hidetest: no Ticker window found; launch Ticker.app first"); return
    }
    log("hidetest: target window \(w.windowID) '\(w.title ?? "")' pid=\(app.processIdentifier) axAllowed=\(axCheck(prompt: false, targets: target))")
    let (err, axw) = axWindows(pid: app.processIdentifier)
    guard err == .success, let ax = axw.first(where: { (axGet($0, kAXTitleAttribute) as String?) == w.title }) ?? axw.first else {
        log("hidetest: AX windows failed err=\(err.rawValue) (kAXErrorAPIDisabled=\(AXError.apiDisabled.rawValue))"); return
    }
    let t = Thumb(w)
    try await t.start(maxDim: 240, fps: 30)
    let panel = await MainActor.run { makePanel([t], cell: 260) }
    _ = panel
    let origin = axPoint(ax) ?? .zero, size = axSize(ax) ?? .zero
    let screen = await MainActor.run { NSScreen.main!.frame }

    func measure(_ name: String) async throws {
        _ = t.take()
        try await Task.sleep(nanoseconds: UInt64(phase * 1e9))
        let f = t.take()
        log(String(format: "  phase %-22@ fps=%5.1f  axPos=%@ frameSize=%@", name as NSString, Double(f) / phase,
                   "\(axPoint(ax).map { "\($0)" } ?? "nil")" as NSString, "\(t.lastSize)" as NSString))
    }
    func timed(_ label: String, _ body: () -> AXError) {
        let t0 = Date(); let e = body()
        log(String(format: "  %@ -> err=%d in %.2fms", label as NSString, e.rawValue, Date().timeIntervalSince(t0) * 1000))
    }

    try await measure("baseline")

    timed("move offscreen (bottom-right corner)") { axSetPoint(ax, CGPoint(x: screen.maxX - 1, y: screen.maxY - 1)) }
    try await measure("offscreen")
    timed("restore position") { axSetPoint(ax, origin) }
    try await measure("restored")

    timed("resize to 1200x800") { axSetSize(ax, CGSize(width: 1200, height: 800)) }
    try await measure("resized")
    timed("restore size") { axSetSize(ax, size) }

    await MainActor.run { _ = app.hide() }
    try await measure("app hidden")
    await MainActor.run { _ = app.unhide() }
    try await measure("app unhidden")

    timed("minimize") { axSetBool(ax, kAXMinimizedAttribute, true) }
    try await measure("minimized")
    timed("unminimize") { axSetBool(ax, kAXMinimizedAttribute, false) }
    try await measure("unminimized")

    // Occlusion: cover the window with an opaque window of ours
    let cover = await MainActor.run { () -> NSWindow in
        let r = NSRect(x: screen.minX, y: screen.minY, width: screen.width, height: screen.height)
        let cw = NSWindow(contentRect: r, styleMask: [.borderless], backing: .buffered, defer: false)
        cw.backgroundColor = .darkGray; cw.level = .normal; cw.orderFrontRegardless(); return cw
    }
    try await measure("fully occluded")
    await MainActor.run { cover.orderOut(nil) }
    try await t.stream?.stopCapture()
}

// MARK: - main
log("=== OneWindowSpike mode=\(mode) pid=\(getpid()) bundle=\(Bundle.main.bundleIdentifier ?? "nil") macOS=\(ProcessInfo.processInfo.operatingSystemVersionString)")
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

Task {
    do {
        switch mode {
        case "perm":
            logPermissions("status")
        case "permprompt":
            logPermissions("before")
            let ax = axCheck(prompt: true, targets: kAXTrustedCheckTargetAllApplications)
            log("AX all-apps prompt returned \(ax)")
            let sc = CGRequestScreenCaptureAccess()
            log("CGRequestScreenCaptureAccess returned \(sc)")
            // Poll for up to 3 minutes so we can see when grants land (and whether they apply without relaunch)
            var last = ""
            for _ in 0..<90 {
                let now = "ax=\(AXIsProcessTrusted()) allApps=\(axCheck(prompt: false, targets: kAXTrustedCheckTargetAllApplications)) ticker=\(axCheck(prompt: false, targets: tickerBundle)) sc=\(CGPreflightScreenCaptureAccess())"
                if now != last { log("poll: \(now)"); last = now }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
        case "axprompt":
            // --target all | <bundle id>[,<bundle id>...] | none
            let tgt = arg("--target") ?? "all"
            let t: Any? = tgt == "all" ? kAXTrustedCheckTargetAllApplications : tgt == "none" ? nil : tgt.split(separator: ",").map(String.init)
            log("axprompt target=\(tgt) returned \(axCheck(prompt: true, targets: t))")
            var last = ""
            for _ in 0..<60 {
                let now = "ax=\(AXIsProcessTrusted()) allApps=\(axCheck(prompt: false, targets: kAXTrustedCheckTargetAllApplications)) ticker=\(axCheck(prompt: false, targets: tickerBundle)) sc=\(CGPreflightScreenCaptureAccess())"
                if now != last { log("poll: \(now)"); last = now }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
        case "shot":
            let c = try await shareable()
            let only = arg("--bundle")
            for w in c.windows where isNormal(w) && (w.title ?? "") != "" && (only == nil || w.owningApplication?.bundleIdentifier == only) {
                let cfg = SCStreamConfiguration(); cfg.width = 240; cfg.height = max(2, Int(240 * w.frame.height / max(w.frame.width, 1)))
                let t0 = Date()
                do {
                    let img = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg)
                    // mean luminance + variance to tell a real image from a blank one
                    let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    ctx.draw(img, in: CGRect(x: 0, y: 0, width: 16, height: 16))
                    let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
                    var lum: [Double] = []; for i in 0..<256 { lum.append(Double(px[i*4]) + Double(px[i*4+1]) + Double(px[i*4+2])) }
                    let mean = lum.reduce(0, +) / 256, varc = lum.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / 256
                    log(String(format: "shot %@ onScreen=%d '%@' -> %dx%d mean=%.0f var=%.0f in %.0fms", (w.owningApplication?.bundleIdentifier ?? "?") as NSString, w.isOnScreen ? 1 : 0, (w.title ?? "") as NSString, img.width, img.height, mean, varc, Date().timeIntervalSince(t0) * 1000))
                } catch { log("shot \(w.owningApplication?.bundleIdentifier ?? "?") '\(w.title ?? "")' failed: \(error)") }
            }
        case "fstest":
            let c = try await shareable()
            guard let w = c.windows.first(where: { $0.owningApplication?.bundleIdentifier == tickerBundle && isNormal($0) && $0.isOnScreen }) else { log("no ticker"); break }
            let pid = w.owningApplication!.processID
            let (_, axw) = axWindows(pid: pid); guard let ax = axw.first else { log("no ax window"); break }
            let t = Thumb(w); try await t.start(maxDim: 240, fps: 30)
            func state(_ tag: String) async throws {
                _ = t.take(); try await Task.sleep(nanoseconds: 3_000_000_000)
                let fs: Bool? = axGet(ax, "AXFullScreen")
                let sc = try await shareable(); let me = sc.windows.first { $0.windowID == w.windowID }
                let (e, list) = axWindows(pid: pid)
                log("  \(tag): fps=\(String(format: "%.1f", Double(t.take()) / 3)) axFullScreen=\(fs.map(String.init) ?? "nil") axPos=\(axPoint(ax).map { "\($0)" } ?? "nil") axSize=\(axSize(ax).map { "\($0)" } ?? "nil") sckOnScreen=\(me?.isOnScreen ?? false) sckFrame=\(me.map { "\($0.frame)" } ?? "gone") appAXWindows=\(list.count) err=\(e.rawValue)")
            }
            try await state("normal")
            log("  set AXFullScreen=true -> \(axSetBool(ax, "AXFullScreen", true).rawValue)")
            try await Task.sleep(nanoseconds: 1_000_000_000)
            try await state("fullscreen")
            log("  set AXFullScreen=false -> \(axSetBool(ax, "AXFullScreen", false).rawValue)")
            try await Task.sleep(nanoseconds: 1_000_000_000)
            try await state("exited")
            log("  move+resize after exit -> \(axSetPoint(ax, CGPoint(x: 300, y: 100)).rawValue) \(axSetSize(ax, CGSize(width: 900, height: 600)).rawValue)")
            try await state("placed")
        case "occlude":
            // Long occlusion test: --bundle <id> [--title substr] --dur 60
            let target = arg("--bundle") ?? tickerBundle, sub = arg("--title"), dur = argInt("--dur", 60)
            let c = try await shareable()
            guard let w = c.windows.first(where: { $0.owningApplication?.bundleIdentifier == target && isNormal($0) && $0.isOnScreen && (sub == nil || ($0.title ?? "").contains(sub!)) }) else { log("occlude: no window"); break }
            log("occlude: '\(w.title ?? "")' \(target) dur=\(dur)s")
            let t = Thumb(w); try await t.start(maxDim: 240, fps: 30)
            func phase(_ name: String, _ secs: Int) async throws {
                for i in stride(from: 5, through: secs, by: 5) {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    let (f, d, idl) = t.take3()
                    log(String(format: "  %@ t=%3ds delivered=%5.1f distinct=%5.1f idle=%5.1f", name as NSString, i, Double(f) / 5, Double(d) / 5, Double(idl) / 5))
                }
            }
            _ = t.take3()
            try await phase("visible ", 10)
            let screen = await MainActor.run { NSScreen.main!.frame }
            if arg("--method") == "offscreen" {
                let (_, axw) = axWindows(pid: w.owningApplication!.processID)
                guard let ax = axw.first(where: { (axGet($0, kAXTitleAttribute) as String?) == w.title }) ?? axw.first else { log("no ax"); break }
                let orig = axPoint(ax) ?? .zero
                let dx = Double(arg("--visible") ?? "1") ?? 1
                axSetPoint(ax, CGPoint(x: screen.maxX - dx, y: screen.maxY - dx))
                log("  moved off-screen, requested \(dx)px visible, now at \(axPoint(ax).map { "\($0)" } ?? "nil") size \(axSize(ax).map { "\($0)" } ?? "nil")")
                try await phase("offscrn ", dur)
                axSetPoint(ax, orig)
                try await phase("restored", 10)
                try await t.stream?.stopCapture()
                break
            }
            let cover = await MainActor.run { () -> NSWindow in
                let cw = NSWindow(contentRect: screen, styleMask: [.borderless], backing: .buffered, defer: false)
                cw.backgroundColor = .darkGray; cw.level = .normal; cw.orderFrontRegardless(); return cw
            }
            let coverID = await MainActor.run { cover.windowNumber }
            let order = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { $0[kCGWindowNumber as String] as? Int }
            log("  cover window \(coverID) front-to-back index=\(order.firstIndex(of: coverID) ?? -1), target \(w.windowID) index=\(order.firstIndex(of: Int(w.windowID)) ?? -1)")
            try await phase("covered ", dur)
            await MainActor.run { cover.orderOut(nil) }
            try await phase("uncover ", 10)
            try await t.stream?.stopCapture()
        case "park":
            // Park all Ticker windows off-screen, staggered 1px apart (--step), and check every one stays live.
            let dur = argInt("--dur", 30), step = Double(argInt("--step", 1))
            let c = try await shareable()
            let ws = c.windows.filter { $0.owningApplication?.bundleIdentifier == tickerBundle && isNormal($0) && $0.isOnScreen }
            guard let pid = ws.first?.owningApplication?.processID else { log("no ticker"); break }
            let (_, axw) = axWindows(pid: pid)
            let screen = await MainActor.run { NSScreen.main!.frame }
            var thumbs: [Thumb] = []
            // furthest-from-edge first, then raise nearer ones on top so each keeps its own column
            let pairs = ws.compactMap { w in axw.first(where: { (axGet($0, kAXTitleAttribute) as String?) == w.title }).map { (w, $0) } }
            for (i, (w, ax)) in pairs.enumerated().reversed() {
                axSetPoint(ax, CGPoint(x: screen.maxX - step * Double(i + 1), y: screen.maxY - 1))
                AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                log("  parked '\(w.title ?? "")' at \(axPoint(ax).map { "\($0)" } ?? "nil")")
            }
            for (w, _) in pairs { let t = Thumb(w); try await t.start(maxDim: 240, fps: 30); thumbs.append(t) }
            _ = thumbs.map { $0.take3() }
            for i in stride(from: 5, through: dur, by: 5) {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                log("  t=\(i)s distinct fps per window: " + thumbs.map { String(format: "%.1f", Double($0.take3().1) / 5) }.joined(separator: " "))
            }
            for t in thumbs { try? await t.stream?.stopCapture() }
        case "coveredshot":
            // Can we snapshot a covered (stale) window? --bundle <id> [--title substr] --wait 20
            let target = arg("--bundle") ?? tickerBundle, sub = arg("--title"), wait = argInt("--wait", 20)
            let c = try await shareable()
            guard let w = c.windows.first(where: { $0.owningApplication?.bundleIdentifier == target && isNormal($0) && $0.isOnScreen && (sub == nil || ($0.title ?? "").contains(sub!)) }) else { log("no window"); break }
            func shotLog(_ tag: String) async -> UInt64? {
                let (img, msg) = await snapshot(w)
                if let img { let f = fingerprint(img); log(String(format: "  %@: %@ hash=%016llx mean=%.0f var=%.0f", tag as NSString, msg as NSString, f.hash, f.mean, f.variance)); return f.hash }
                log("  \(tag): \(msg)"); return nil
            }
            log("coveredshot: '\(w.title ?? "")' \(target)")
            let a = await shotLog("visible #1"); try await Task.sleep(nanoseconds: 500_000_000)
            let b = await shotLog("visible #2")
            log("  visible shots differ: \(a != b)")
            let screen = await MainActor.run { NSScreen.main!.frame }
            let cover = await MainActor.run { () -> NSWindow in
                let cw = NSWindow(contentRect: screen, styleMask: [.borderless], backing: .buffered, defer: false)
                cw.backgroundColor = .darkGray; cw.level = .normal; cw.orderFrontRegardless(); return cw }
            try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
            let c1 = await shotLog("covered \(wait)s #1"); try await Task.sleep(nanoseconds: 2_000_000_000)
            let c2 = await shotLog("covered \(wait)s+2s #2")
            log("  covered shots differ (live?): \(c1 != c2)")
            await MainActor.run { cover.orderOut(nil) }
            try await Task.sleep(nanoseconds: 1_000_000_000)
            _ = await shotLog("uncovered")
        case "order":
            // Can our panel be ordered directly below another app's window? Uses the frontmost Ticker window as target.
            let c = try await shareable()
            guard let w = c.windows.first(where: { $0.owningApplication?.bundleIdentifier == tickerBundle && isNormal($0) && $0.isOnScreen }) else { log("no ticker"); break }
            func zorder() -> [Int] { (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { $0[kCGWindowNumber as String] as? Int } }
            let others = c.windows.filter { $0.isOnScreen && $0.windowLayer == 0 && $0.windowID != w.windowID && isNormal($0) }.map { Int($0.windowID) }
            let panel = await MainActor.run { () -> NSPanel in
                let p = NSPanel(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 800), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                p.backgroundColor = NSColor.systemPurple.withAlphaComponent(0.85); p.level = .normal; p.hidesOnDeactivate = false
                p.order(.below, relativeTo: Int(w.windowID)); return p }
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let pid = await MainActor.run { panel.windowNumber }
            var z = zorder()
            log("order: target \(w.windowID) idx=\(z.firstIndex(of: Int(w.windowID)) ?? -1) panel \(pid) idx=\(z.firstIndex(of: pid) ?? -1); other app windows idx=\(others.compactMap { z.firstIndex(of: $0) })")
            // Activate another app and see if the panel keeps its relative place
            await MainActor.run { _ = NSRunningApplication(processIdentifier: w.owningApplication!.processID)?.activate() }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            z = zorder()
            log("after activating target app: target idx=\(z.firstIndex(of: Int(w.windowID)) ?? -1) panel idx=\(z.firstIndex(of: pid) ?? -1) others=\(others.compactMap { z.firstIndex(of: $0) })")
            try await Task.sleep(nanoseconds: 3_000_000_000)
            await MainActor.run { panel.orderOut(nil) }
        case "hwcap":
            // Window-server capture of hidden / minimized windows (stage-manager's capture_fast route).
            // --bundle <id>; Ticker draws a changing hue, so differing hashes = fresh content.
            let target = arg("--bundle") ?? tickerBundle
            guard let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
                  let mainSym = dlsym(sky, "SLSMainConnectionID"), let hwSym = dlsym(sky, "SLSHWCaptureWindowList") else { log("hwcap: symbols missing"); break }
            typealias FnMain = @convention(c) () -> Int32
            typealias FnHw = @convention(c) (Int32, UnsafePointer<UInt32>, UInt32, UInt32) -> Unmanaged<CFArray>?
            typealias FnListImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            let cid = unsafeBitCast(mainSym, to: FnMain.self)()
            let hw = unsafeBitCast(hwSym, to: FnHw.self)
            let listImage = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map { unsafeBitCast($0, to: FnListImage.self) }
            let c = try await shareable()
            guard let w = c.windows.first(where: { $0.owningApplication?.bundleIdentifier == target && isNormal($0) }),
                  let app = NSRunningApplication(processIdentifier: w.owningApplication!.processID) else { log("hwcap: no window"); break }
            var wid = w.windowID
            func shoot(_ tag: String) {
                let t0 = Date()
                var parts: [String] = []
                if let arr = hw(cid, &wid, 1, (1 << 8) | (1 << 11))?.takeRetainedValue() as? [CGImage], let img = arr.first {
                    let f = fingerprint(img)
                    parts.append(String(format: "HW %dx%d hash=%016llx mean=%.0f (%.0fms)", img.width, img.height, f.hash, f.mean, Date().timeIntervalSince(t0) * 1000))
                } else { parts.append("HW nil") }
                let t1 = Date()
                if let li = listImage, let img = li(.null, 1 << 3, wid, (1 << 0) | (1 << 3))?.takeRetainedValue() {
                    let f = fingerprint(img)
                    parts.append(String(format: "LIST %dx%d hash=%016llx mean=%.0f (%.0fms)", img.width, img.height, f.hash, f.mean, Date().timeIntervalSince(t1) * 1000))
                } else { parts.append("LIST nil") }
                log("  \(tag): " + parts.joined(separator: " | "))
            }
            let (_, axw) = axWindows(pid: app.processIdentifier)
            let ax = axw.first
            log("hwcap: \(target) window \(wid)")
            shoot("visible #1"); try await Task.sleep(nanoseconds: 300_000_000); shoot("visible #2")
            await MainActor.run { _ = app.hide() }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            shoot("hidden #1"); try await Task.sleep(nanoseconds: 1_000_000_000); shoot("hidden #2 (+1s)")
            try await Task.sleep(nanoseconds: 5_000_000_000); shoot("hidden #3 (+6s)")
            await MainActor.run { _ = app.unhide() }
            try await Task.sleep(nanoseconds: 1_000_000_000)
            if let ax {
                axSetBool(ax, kAXMinimizedAttribute, true)
                try await Task.sleep(nanoseconds: 1_500_000_000)
                shoot("minimized #1"); try await Task.sleep(nanoseconds: 1_000_000_000); shoot("minimized #2 (+1s)")
                axSetBool(ax, kAXMinimizedAttribute, false)
            }
        case "save":
            // Save a PNG of the main display, or of one window: --bundle <id> [--title substr] --out <path>
            let out = arg("--out") ?? "/tmp/onewindow-shot.png"
            let c = try await shareable()
            let filter: SCContentFilter
            let cfg = SCStreamConfiguration()
            if let target = arg("--bundle") {
                let sub = arg("--title")
                guard let w = c.windows.first(where: { $0.owningApplication?.bundleIdentifier == target && $0.isOnScreen && $0.windowLayer == 0
                    && (sub == nil || ($0.title ?? "").contains(sub!)) }) else { log("save: no window"); break }
                filter = SCContentFilter(desktopIndependentWindow: w)
                cfg.width = Int(w.frame.width * 2); cfg.height = Int(w.frame.height * 2)
            } else {
                guard let d = c.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { break }
                filter = SCContentFilter(display: d, excludingWindows: [])
                cfg.width = d.width; cfg.height = d.height
            }
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            if let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
                log("save: wrote \(out) \(img.width)x\(img.height)")
            }
        case "axmove":
            // Move (and optionally resize) the focused window of an app: --bundle <id> --x N --y N [--w N --h N]
            guard let target = arg("--bundle"), let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == target }),
                  let win: AXUIElement = axGet(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute) else { log("axmove: no window"); break }
            let before = "\(axPoint(win).map { "\($0)" } ?? "?") \(axSize(win).map { "\($0)" } ?? "?")"
            axSetPoint(win, CGPoint(x: argInt("--x", 0), y: argInt("--y", 40)))
            if let w = arg("--w").flatMap(Int.init), let h = arg("--h").flatMap(Int.init) { axSetSize(win, CGSize(width: w, height: h)) }
            log("axmove: before \(before) right after \(axPoint(win).map { "\($0)" } ?? "?")")
            try await Task.sleep(nanoseconds: 1_000_000_000)
            log("axmove: 1 s later \(axPoint(win).map { "\($0)" } ?? "?") \(axSize(win).map { "\($0)" } ?? "?")")
        case "groups": try await modeGroups()
        case "drag": try await modeDrag()
        case "minwidth": await modeMinWidth()
        case "enhanced": await modeEnhanced()
        case "close": await modeClose()
        case "frames": await modeFrames()
        case "list": try await modeList()
        case "thumbs": try await modeThumbs()
        case "hidetest": try await modeHideTest()
        default: log("unknown mode")
        }
    } catch { log("ERROR \(error)") }
    finish()
}
app.run()
