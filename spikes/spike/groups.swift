// Spike for window groups: two windows side by side, shown, hidden and dragged together.
// Needs two Ticker processes (the first with two windows) at floating level, so a running OneWindow ignores them:
//   open -n Ticker.app --args --windows 2 --floating 1 …; open -n Ticker.app --args --floating 1 …
import AppKit
import ApplicationServices
import ImageIO
import ScreenCaptureKit

private func onScreen(_ id: CGWindowID) -> Bool {
    ((CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first?[kCGWindowIsOnscreen as String] as? Bool) ?? false
}
private func serverFrame(_ id: CGWindowID) -> CGRect {
    ((CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first?[kCGWindowBounds as String] as? NSDictionary)
        .flatMap { CGRect(dictionaryRepresentation: $0) } ?? .null
}
private func wid(_ el: AXUIElement) -> CGWindowID {
    typealias Fn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    let fn = unsafeBitCast(dlsym(dlopen(nil, RTLD_LAZY), "_AXUIElementGetWindow"), to: Fn.self)
    var id: CGWindowID = 0; _ = fn(el, &id); return id
}
private func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
private func ms(_ n: Double) async { try? await Task.sleep(nanoseconds: UInt64(n * 1e6)) }
private func stats(_ v: [Double]) -> String {
    let s = v.sorted(); guard !s.isEmpty else { return "none" }
    return String(format: "n=%d median=%.1f p95=%.1f max=%.1f ms", s.count, s[s.count / 2], s[min(s.count - 1, Int(Double(s.count) * 0.95))], s.last!)
}
@MainActor private func until(_ limit: Double = 1500, _ ok: () -> Bool) async -> Double? {
    let t = now(); while now() - t < limit { if ok() { return now() - t }; await ms(2) }; return nil
}
private func front() -> pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }
private func idle() -> Double { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) }

@MainActor private final class Seen {
    var down = 0, drag = 0, up = 0, moved = 0, resized = 0
    var gaps: [Double] = [], last = 0.0
    func reset() { down = 0; drag = 0; up = 0; moved = 0; resized = 0; gaps = []; last = 0 }
}
private let seen = MainActor.assumeIsolated { Seen() }

private func post(_ type: CGEventType, _ p: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}
/// Presses at `path[0]`, drags through the points (30 steps each), releases. `at` runs after each leg.
@MainActor private func drag(_ path: [CGPoint], at: (Int) async -> Void = { _ in }) async {
    post(.mouseMoved, path[0]); await ms(60); post(.leftMouseDown, path[0]); await ms(60)
    for i in 1..<path.count {
        for k in 1...30 {
            let f = Double(k) / 30
            post(.leftMouseDragged, CGPoint(x: path[i-1].x + (path[i].x - path[i-1].x) * f, y: path[i-1].y + (path[i].y - path[i-1].y) * f))
            await ms(8)
        }
        await ms(60); await at(i)
    }
    post(.leftMouseUp, path.last!); await ms(200)
}

private final class ProbePanel: NSPanel {
    var log: [String: Int] = [:]
    var outside = 0
    override func sendEvent(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown: log["down", default: 0] += 1
        case .leftMouseDragged:
            log["drag", default: 0] += 1
            if !frame.contains(NSEvent.mouseLocation) { outside += 1 }
        case .leftMouseUp: log["up", default: 0] += 1
        default: super.sendEvent(e)
        }
    }
}

@MainActor func modeGroups() async throws {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: tickerBundle)
    let sets = apps.map { (app: $0, wins: axWindows(pid: $0.processIdentifier).1) }.sorted { $0.wins.count > $1.wins.count }
    guard sets.count == 2, sets[0].wins.count == 2, sets[1].wins.count == 1 else { log("need Tickers with 2 and 1 windows, got \(sets.map(\.wins.count))"); return }
    let (appA, appB) = (sets[0].app, sets[1].app)
    let a = sets[0].wins[0], a2 = sets[0].wins[1], b = sets[1].wins[0]
    let (ia, ia2, ib) = (wid(a), wid(a2), wid(b))
    let pa = appA.processIdentifier
    let home = CGEvent(source: nil)?.location ?? .zero

    // 1. Resizing: how long the call takes, and until the window server shows the new size.
    var call: [Double] = [], shown: [Double] = []
    for i in 0..<20 {
        let w: CGFloat = i % 2 == 0 ? 600 : 900
        let t = now(); axSetSize(b, CGSize(width: w, height: 500)); call.append(now() - t)
        if let d = await until(500, { abs(serverFrame(ib).width - w) < 1 }) { shown.append(now() - t); _ = d }
        await ms(30)
    }
    log("1 resize: call \(stats(call)); on screen \(stats(shown))")

    // 2. Sliding a window with AX, one call per 60 Hz frame.
    call = []; var late = 0
    for i in 0..<60 {
        let t = now(); axSetPoint(b, CGPoint(x: 400 + Double(i) * 5, y: 300)); let d = now() - t
        call.append(d); if d > 16 { late += 1 } else { await ms(16 - d) }
    }
    log("2 slide: call \(stats(call)), over one frame: \(late)")

    // 3. Both apps hidden; the group comes back: partner unhidden only, focused one activated.
    func focusA() {
        appA.unhide(); axSetBool(a, kAXMinimizedAttribute, false)
        NSApp.activate(ignoringOtherApps: true); appA.activate(from: .current, options: [])
        axSetBool(AXUIElementCreateApplication(pa), kAXFrontmostAttribute, true)
        axSetBool(a, kAXMainAttribute, true); AXUIElementPerformAction(a, kAXRaiseAction as CFString)
    }
    for partnerFirst in [true, false] {
        var ta: [Double] = [], tb: [Double] = [], kept = 0
        for _ in 0..<6 {
            appA.hide(); appB.hide(); _ = await until { !onScreen(ia) && !onScreen(ib) }; await ms(150)
            let t = now()
            if partnerFirst { appB.unhide(); focusA() } else { focusA(); appB.unhide() }
            var da: Double?, db: Double?
            _ = await until(1500) { if da == nil, onScreen(ia) { da = now() - t }; if db == nil, onScreen(ib) { db = now() - t }; return da != nil && db != nil }
            if let da { ta.append(da) }; if let db { tb.append(db) }
            await ms(400); if front() == pa { kept += 1 }
        }
        log("3 show group (partner \(partnerFirst ? "first" : "last")): focused \(stats(ta)); partner \(stats(tb)); focus right \(kept)/6")
    }

    // 4. Like ⌘Tab: A is already frontmost, only then the hidden partner is unhidden.
    var kept = 0, tb: [Double] = []
    for _ in 0..<6 {
        appB.hide(); _ = await until { !onScreen(ib) }; focusA(); _ = await until { front() == pa }; await ms(150)
        appB.unhide(); if let d = await until(1500, { onScreen(ib) }) { tb.append(d) }
        await ms(400); if front() == pa { kept += 1 }
    }
    log("4 partner unhidden after a focus change: \(stats(tb)); focus stayed \(kept)/6")

    // 5. Partner in the same app, minimized: does un-minimizing steal the focused window?
    kept = 0; tb = []
    for _ in 0..<4 {
        axSetBool(a2, kAXMinimizedAttribute, true); _ = await until(3000) { !onScreen(ia2) }; focusA(); await ms(500)
        let t = now(); axSetBool(a2, kAXMinimizedAttribute, false); _ = await until(3000) { onScreen(ia2) }; tb.append(now() - t); await ms(700)
        if let f: AXUIElement = axGet(AXUIElementCreateApplication(pa), kAXFocusedWindowAttribute), wid(f) == ia { kept += 1 }
        axSetBool(a, kAXMainAttribute, true); await ms(100)
        if let f: AXUIElement = axGet(AXUIElementCreateApplication(pa), kAXFocusedWindowAttribute) { log("  refocus by AXMain works: \(wid(f) == ia)") }
    }
    log("5 same-app partner un-minimized: \(stats(tb)); focus stayed \(kept)/4")
    axSetBool(a2, kAXMinimizedAttribute, true)

    // Mouse tests: wait until the user leaves the mouse and keyboard alone.
    guard await until(120_000, { idle() > 5 }) != nil else { log("user busy: mouse tests skipped"); return }
    let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { e in
        MainActor.assumeIsolated {
            switch e.type {
            case .leftMouseDown: seen.down += 1
            case .leftMouseUp: seen.up += 1
            default: let t = now(); if seen.last > 0 { seen.gaps.append(t - seen.last) }; seen.last = t; seen.drag += 1
            }
        }
    }
    var obs: AXObserver?
    AXObserverCreate(pa, { _, _, n, _ in MainActor.assumeIsolated {
        if n as String == kAXWindowMovedNotification { seen.moved += 1 } else { seen.resized += 1 }
    } }, &obs)
    for n in [kAXWindowMovedNotification, kAXWindowResizedNotification] { AXObserverAddNotification(obs!, AXUIElementCreateApplication(pa), n as CFString, nil) }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs!), .commonModes)
    func place() async { focusA(); axSetPoint(a, CGPoint(x: 500, y: 300)); axSetSize(a, CGSize(width: 700, height: 500)); await ms(300); seen.reset() }
    func grip() -> CGPoint { let f = serverFrame(ia); return CGPoint(x: f.midX, y: f.minY + 12) }

    // 6. Title-bar drag seen from outside, while the partner is resized.
    await place(); var g = grip(); var f0 = serverFrame(ia); var d6 = 0.0
    await drag([g, CGPoint(x: g.x + 250, y: g.y + 60), CGPoint(x: g.x - 250, y: g.y + 60)]) { i in
        if i == 1 { let t = now(); axSetSize(b, CGSize(width: 650, height: 500)); d6 = now() - t }
    }
    log("6 title-bar drag: down=\(seen.down) drag=\(seen.drag) up=\(seen.up) gaps \(stats(seen.gaps)); AX moved=\(seen.moved) resized=\(seen.resized); window moved by \(serverFrame(ia).minX - f0.minX) (want -250); partner resize mid-drag \(String(format: "%.1f", d6)) ms")

    // 7. The dragged window resized mid-drag: does it still follow the pointer?
    await place(); g = grip(); f0 = serverFrame(ia); var mid = CGRect.null
    await drag([g, CGPoint(x: g.x + 100, y: g.y + 40), CGPoint(x: g.x + 250, y: g.y + 40)]) { i in
        if i == 1 { axSetSize(a, CGSize(width: 450, height: 500)); await ms(50); mid = serverFrame(ia) }
    }
    log("7 resized mid-drag: start \(f0) after resize \(mid) end \(serverFrame(ia))")

    // 8. The dragged window's app hidden mid-drag: do the drag and release still reach us?
    await place(); g = grip(); var atHide = (0, 0)
    await drag([g, CGPoint(x: g.x - 100, y: g.y + 40), CGPoint(x: g.x - 300, y: g.y + 40)]) { i in
        if i == 1 { atHide = (seen.drag, seen.up); appA.hide(); _ = await until { !onScreen(ia) } }
    }
    log("8 hidden mid-drag: drags before=\(atHide.0) after=\(seen.drag - atHide.0), up=\(seen.up), on screen after=\(onScreen(ia)), buttons=\(NSEvent.pressedMouseButtons)")
    await ms(200); focusA(); await ms(300)
    log("  shown again at \(serverFrame(ia))")

    // 9. Drag out of our own non-activating panel: do events keep coming outside it?
    let panel = ProbePanel(contentRect: NSRect(x: 300, y: 300, width: 200, height: 300), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.level = .floating; panel.backgroundColor = .systemTeal; panel.ignoresMouseEvents = false; panel.orderFrontRegardless(); await ms(200)
    let frontBefore = front(), h = NSScreen.screens[0].frame.height
    await drag([CGPoint(x: 400, y: h - 450), CGPoint(x: 900, y: h - 500)])
    log("9 drag out of our panel: \(panel.log) outside=\(panel.outside); front app unchanged=\(front() == frontBefore)")
    panel.orderOut(nil)
    if let monitor { NSEvent.removeMonitor(monitor) }
    post(.mouseMoved, home)
}

/// Can a minimum width be found by asking for a narrower window and reading back, also while the app is hidden
/// or the window minimized? One Ticker: open -n Ticker.app --args --floating 1 --w 1000 --minw 800
@MainActor func modeMinWidth() async {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: tickerBundle).first,
          let w = axWindows(pid: app.processIdentifier).1.first else { log("no Ticker"); return }
    var names: CFArray?
    AXUIElementCopyAttributeNames(w, &names)
    log("attributes mentioning size: \((names as? [String] ?? []).filter { $0.lowercased().contains("size") })")
    func probe(_ tag: String) async {
        let before = axSize(w) ?? .zero, t = now()
        let e = axSetSize(w, CGSize(width: 600, height: before.height))
        let read = axSize(w) ?? .zero, d = now() - t
        axSetSize(w, before); await ms(200)
        log("\(tag): asked 600 of \(before.width), error \(e.rawValue), read back \(read.width) after \(String(format: "%.1f", d)) ms; restored to \(axSize(w)?.width ?? 0)")
    }
    await probe("visible")
    app.hide(); await ms(600); await probe("app hidden"); app.unhide(); await ms(600)
    axSetBool(w, kAXMinimizedAttribute, true); await ms(1200); await probe("minimized"); axSetBool(w, kAXMinimizedAttribute, false); await ms(600)
}

/// Drives a running OneWindow: --path "x,y;x,y;…" [--option 1] [--slip 0] [--hover 1] [--shots /dir]: presses at the first point, drags through
/// the others (with ⌥ held at the press if asked), releases. One point is a click. Saves the display after every leg and at the end.
@MainActor func modeDrag() async throws {
    let pts = (arg("--path") ?? "").split(separator: ";").map { p -> CGPoint in
        let c = p.split(separator: ",").compactMap { Double($0) }; return CGPoint(x: c[0], y: c[1])
    }
    guard await until(60_000, { idle() > 3 }) != nil else { log("user busy"); return }
    let display = try await shareable().displays.first { $0.displayID == CGMainDisplayID() }!
    func shot(_ name: String) async {
        guard let dir = arg("--shots") else { return }
        let cfg = SCStreamConfiguration(); cfg.width = display.width; cfg.height = display.height
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir + "/" + name + ".png") as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
    }
    let home = CGEvent(source: nil)?.location ?? .zero
    let option = argInt("--option", 0) == 1
    func send(_ type: CGEventType, _ p: CGPoint) {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
        e?.flags = option ? .maskAlternate : []   // else a ⌥ posted earlier can stick
        e?.post(tap: .cghidEventTap)
    }
    if arg("--hover") != nil {   // only rest the pointer on every point
        for (i, p) in pts.enumerated() { send(.mouseMoved, p); await ms(350); await shot("hover\(i)") }
        send(.mouseMoved, home)
        return
    }
    if let code = arg("--cmdkey").flatMap(Int.init) {   // ⌘ with a key, e.g. 4 for ⌘H
        for (key, down) in [(55, true), (code, true), (code, false), (55, false)] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: down)
            e?.flags = key == 55 && !down ? [] : .maskCommand
            e?.post(tap: .cghidEventTap); await ms(60)
        }
    } else if arg("--cmdtab") != nil {   // a real ⌘Tab instead of the mouse
        for (key, down) in [(55, true), (48, true), (48, false), (55, false)] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: down)
            e?.flags = key == 55 && !down ? [] : .maskCommand
            e?.post(tap: .cghidEventTap); await ms(60)
        }
    } else if arg("--clicks") != nil {   // a quick click on every point
        for (i, p) in pts.enumerated() {
            let slipped = CGPoint(x: p.x, y: p.y + Double(argInt("--slip", 0)))
            for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: type == .leftMouseUp ? slipped : p, mouseButton: .left)
                e?.flags = []
                if type != .mouseMoved { e?.setIntegerValueField(.mouseEventClickState, value: Int64(i + 1)) }
                e?.post(tap: .cghidEventTap); await ms(30)
                if type == .leftMouseDown, argInt("--slip", 0) > 0 {   // the pointer slips while pressed
                    send(.leftMouseDragged, slipped); await ms(30)
                }
            }
            await ms(Double(argInt("--gap", 60)))
        }
    } else {
    send(.mouseMoved, pts[0]); await ms(150); send(.leftMouseDown, pts[0]); await ms(80)
    for i in pts.indices.dropFirst() {
        for k in 1...40 {
            let f = Double(k) / 40
            send(.leftMouseDragged, CGPoint(x: pts[i-1].x + (pts[i].x - pts[i-1].x) * f, y: pts[i-1].y + (pts[i].y - pts[i-1].y) * f)); await ms(8)
        }
        await ms(argInt("--settle", 450) > 0 ? Double(argInt("--settle", 450)) : 1); await shot("leg\(i)")
    }
    if arg("--escape") != nil {
        for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap); await ms(50) }
        await ms(700); await shot("escaped")
    }
    send(.leftMouseUp, pts.last!)
    }
    await ms(150); await shot("drop"); await ms(1100); await shot("end")
    send(.mouseMoved, home)
    let front = NSWorkspace.shared.frontmostApplication
    log("front: \(front?.localizedName ?? "?") \(front?.processIdentifier ?? 0)")
    for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]]) ?? [] where (w[kCGWindowLayer as String] as? Int) == 0 {
        log("on screen: \(w[kCGWindowOwnerName as String] ?? "?") pid \(w[kCGWindowOwnerPID as String] ?? 0) id \(w[kCGWindowNumber as String] ?? 0) \(NSDictionary(dictionary: w[kCGWindowBounds as String] as? [String: Any] ?? [:]).description.filter { !"\n ".contains($0) })")
    }
}

/// Which running apps have AXEnhancedUserInterface on: AppKit then animates every resize asked for through AX.
@MainActor func modeEnhanced() async {
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier), "AXEnhancedUserInterface" as CFString, &v)
        log("\(app.localizedName ?? "?"): \(e == .success ? "\(v as? Bool ?? false)" : "error \(e.rawValue)")")
    }
}

/// Does pressing the close button through AX work in state --state visible|hidden|minimized, and what tells that the
/// window is gone? One Ticker: open -n Ticker.app --args --floating 1 [--close hide|ask]
@MainActor func modeClose() async {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: tickerBundle).first,
          let w = axWindows(pid: app.processIdentifier).1.first else { log("no Ticker"); return }
    let state = arg("--state") ?? "visible"
    if state == "hidden" { app.hide(); _ = await until(3000) { app.isHidden }; await ms(300) }
    if state == "minimized" { axSetBool(w, kAXMinimizedAttribute, true); await ms(1200) }
    guard let button: AXUIElement = axGet(w, kAXCloseButtonAttribute) else { log("\(state): no close button"); return }
    let t = now(), e = AXUIElementPerformAction(button, kAXPressAction as CFString)
    log("\(state): press error \(e.rawValue) after \(String(format: "%.1f", now() - t)) ms")
    for wait in [20.0, 80, 200, 700] {
        await ms(wait)
        var role: CFTypeRef?
        let r = AXUIElementCopyAttributeValue(w, kAXRoleAttribute as CFString, &role)
        let (le, list) = axWindows(pid: app.processIdentifier)
        let children: [AXUIElement] = axGet(w, kAXChildrenAttribute) ?? []
        let sheet = children.contains { (axGet($0, kAXRoleAttribute) as String?) == kAXSheetRole }
        log("  +\(Int(now() - t)) ms: role error \(r.rawValue); listed \(list.contains { CFEqual($0, w) }) of \(list.count) (error \(le.rawValue)); sheet \(sheet); app hidden \(app.isHidden)")
    }
}

/// The frames an app's windows report through AX: --pid <pid>
@MainActor func modeFrames() async {
    for w in axWindows(pid: pid_t(argInt("--pid", 0))).1 {
        let p = axPoint(w) ?? .zero, s = axSize(w) ?? .zero
        log("ax \(p.x) \(p.y) \(s.width) \(s.height) \((axGet(w, kAXTitleAttribute) as String?) ?? "")")
    }
}
