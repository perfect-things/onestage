import AppKit

/// App delegate: menu-bar item, launch gates, then the window manager.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let store = SettingsStore()
    private lazy var settingsWindow = SettingsWindow(store: store)
    private lazy var manager = WindowManager(store: store)
    private lazy var gate = GateController { [weak self] in self?.manager.start(); self?.rebuildMenu() }
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Diagnostics: `open -n OneWindow.app --args --dump-windows /path/out.txt` lists the windows
        // the tracker would manage, then quits. Launched via `open` so the app's own grants apply.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--dump-windows"), i + 1 < args.count {
            WindowTracker.dump(to: args[i + 1])
            NSApp.terminate(nil)
            return
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.leadinghalf.inset.filled", accessibilityDescription: "OneWindow")
        statusItem = item
        rebuildMenu()
        gate.evaluate()
    }

    /// Put back the windows OneWindow hid or minimized.
    func applicationWillTerminate(_ notification: Notification) {
        manager.stop()
    }

    /// Reopening the app (Finder, Spotlight) opens Settings: there is no main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return false
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: manager.isRunning ? "Pause" : "Resume", action: #selector(togglePause), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit OneWindow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem?.menu = menu
    }

    @objc private func openSettings() { settingsWindow.show() }

    @objc private func togglePause() {
        if manager.isRunning { manager.stop() } else { gate.evaluate() }
        rebuildMenu()
    }
}

public enum OneWindowApp {
    @MainActor public static func run() {
        let app = NSApplication.shared
        let delegate = AppController()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
