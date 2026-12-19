// Ticker: a test app whose windows redraw constantly (stands in for a playing video).
// Usage: open -n Ticker.app --args --windows 10 --fps 30 [--pip 1] [--badges 3,128,dot,none] [--close hide|ask] [--floating 1 --x 300 --y 200 --w 900 --h 500 --minw 0]
import AppKit

final class TickView: NSView {
    var n = 0
    let label: String
    init(frame: NSRect, label: String) { self.label = label; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        let hue = CGFloat(n % 360) / 360
        NSColor(hue: hue, saturation: 0.6, brightness: 0.9, alpha: 1).setFill()
        bounds.fill()
        NSColor.black.setFill()
        let x = CGFloat(n * 7 % Int(max(bounds.width, 1)))
        NSRect(x: x, y: 0, width: 20, height: bounds.height).fill()
        let s = "\(label)  #\(n)" as NSString
        s.draw(at: NSPoint(x: 20, y: bounds.midY),
               withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 36, weight: .bold)])
    }
}

let args = CommandLine.arguments
/// What the close button does: nil closes, "hide" orders the window out (as Messages or Slack do), "ask" shows a sheet.
let onClose = args.firstIndex(of: "--close").map { args[$0 + 1] }
final class Closer: NSObject, NSWindowDelegate {
    func windowShouldClose(_ w: NSWindow) -> Bool {
        if onClose == "hide" { w.orderOut(nil) }
        if onClose == "ask" {
            let a = NSAlert(); a.messageText = "Save changes?"; a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel")
            a.beginSheetModal(for: w) { _ in }
        }
        return onClose == nil
    }
}
let closer = Closer()
func arg(_ k: String, _ d: Int) -> Int { args.firstIndex(of: k).flatMap { Int(args[$0 + 1]) } ?? d }
let count = arg("--windows", 1), fps = arg("--fps", 30)

let app = NSApplication.shared
app.setActivationPolicy(.regular)
var windows: [NSWindow] = []
var views: [TickView] = []
for i in 0..<count {
    let w = NSWindow(contentRect: NSRect(x: arg("--x", 80) + i * 30, y: arg("--y", 80) + i * 30, width: arg("--w", 640), height: arg("--h", 400)),
                     styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    w.title = "Ticker \(i + 1)"
    w.isReleasedWhenClosed = false
    w.delegate = closer
    let v = TickView(frame: w.contentLayoutRect, label: "Ticker \(i + 1)")
    v.autoresizingMask = [.width, .height]
    w.contentView = v
    if arg("--floating", 0) == 1 { w.level = .floating }   // OneWindow ignores windows above layer 0
    if arg("--minw", 0) > 0 { w.contentMinSize = NSSize(width: arg("--minw", 0), height: 200) }
    w.makeKeyAndOrderFront(nil)
    windows.append(w); views.append(v)
}
Timer.scheduledTimer(withTimeInterval: 1.0 / Double(fps), repeats: true) { _ in
    for v in views { v.n += 1; v.needsDisplay = true }
}
if arg("--pip", 0) == 1 {   // a floating window like a browser's picture-in-picture video
    let p = NSWindow(contentRect: NSRect(x: 1150, y: 750, width: 480, height: 270), styleMask: [.borderless], backing: .buffered, defer: false)
    let v = TickView(frame: NSRect(x: 0, y: 0, width: 480, height: 270), label: "PiP")
    p.contentView = v; p.level = .floating; p.orderFront(nil)
    windows.append(p); views.append(v)
}
if let i = args.firstIndex(of: "--badges") {   // Dock badges, one after the other, 8 s each
    let badges = args[i + 1].split(separator: ",").map(String.init)
    var n = 0
    func next() { let b = badges[n % badges.count]; app.dockTile.badgeLabel = b == "none" ? nil : b == "dot" ? " " : b; n += 1 }
    next()
    Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { _ in next() }
}
let menu = NSMenu(), appMenu = NSMenu()   // ⌘H and ⌘N
let appItem = NSMenuItem(); appItem.submenu = appMenu; menu.addItem(appItem)
appMenu.addItem(withTitle: "Hide", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
final class Opener: NSObject {
    @objc func open() {
        let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 640, height: 400), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Ticker new"; w.isReleasedWhenClosed = false; w.delegate = closer
        windows.append(w); w.makeKeyAndOrderFront(nil)
    }
}
let opener = Opener()
let newItem = NSMenuItem(title: "New", action: #selector(Opener.open), keyEquivalent: "n"); newItem.target = opener
appMenu.addItem(newItem)
app.mainMenu = menu
app.activate()
app.run()
