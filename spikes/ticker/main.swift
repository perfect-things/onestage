// Ticker: a test app whose windows redraw constantly (stands in for a playing video).
// Usage: open -n Ticker.app --args --windows 10 --fps 30 [--floating 1 --x 300 --y 200 --w 900 --h 500 --minw 0]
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
app.activate()
app.run()
