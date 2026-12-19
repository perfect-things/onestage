import ApplicationServices
import Darwin

/// Thin wrappers over the Accessibility C API.
enum AX {
    static func app(_ pid: pid_t) -> AXUIElement { AXUIElementCreateApplication(pid) }

    static func value<T>(_ el: AXUIElement, _ attr: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? T
    }

    /// The app's windows. A busy app gets 0.25 s to answer so it can't stall a scan.
    static func windows(of pid: pid_t) -> (AXError, [AXUIElement]) {
        var v: CFTypeRef?
        let a = app(pid)
        AXUIElementSetMessagingTimeout(a, 0.25)
        let e = AXUIElementCopyAttributeValue(a, kAXWindowsAttribute as CFString, &v)
        return (e, (v as? [AXUIElement]) ?? [])
    }

    static func position(_ el: AXUIElement) -> CGPoint? {
        guard let v: AXValue = value(el, kAXPositionAttribute) else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v, .cgPoint, &p) ? p : nil
    }

    static func size(_ el: AXUIElement) -> CGSize? {
        guard let v: AXValue = value(el, kAXSizeAttribute) else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v, .cgSize, &s) ? s : nil
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = position(el), let s = size(el) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func setPosition(_ el: AXUIElement, _ p: CGPoint) {
        var p = p
        AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
    }

    static func setSize(_ el: AXUIElement, _ s: CGSize) {
        var s = s
        AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
    }

    @discardableResult
    static func setFrame(_ el: AXUIElement, _ r: CGRect, resize: Bool) -> AXError {
        // Size, position, size: a window grown past the screen edge first gets clamped by
        // AppKit, so set size again once it is in place.
        var origin = r.origin, size = r.size
        if resize { AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!) }
        let e = AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
        if resize { AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!) }
        return e
    }

    static func isSettable(_ el: AXUIElement, _ attr: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(el, attr as CFString, &settable) == .success && settable.boolValue
    }

    static func raise(_ el: AXUIElement) {
        AXUIElementSetAttributeValue(el, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(el, kAXRaiseAction as CFString)
    }

    static func setBool(_ el: AXUIElement, _ attr: String, _ b: Bool) {
        AXUIElementSetAttributeValue(el, attr as CFString, b ? kCFBooleanTrue : kCFBooleanFalse)
    }
}

/// Access to the private `_AXUIElementGetWindow` (same approach as Wicher), used to map an
/// Accessibility window to its `CGWindowID` — the key shared with ScreenCaptureKit and the
/// window server. There is no public equivalent. If the symbol disappears, `WindowTracker`
/// falls back to matching windows by frame.
enum AXPrivate {
    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let getWindow: GetWindowFn? = {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(sym, to: GetWindowFn.self)
    }()

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let fn = getWindow else { return nil }
        var wid: CGWindowID = 0
        return fn(element, &wid) == .success && wid != 0 ? wid : nil
    }
}
