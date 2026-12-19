import AppKit

/// App delegate: menu-bar item, launch gates, then the window manager.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let store = SettingsStore()
    private lazy var settingsWindow = SettingsWindow(store: store)
    private lazy var manager = WindowManager(store: store)
    private lazy var gate = GateController { [weak self] in self?.manager.start(); self?.rebuildMenu() }
    private var statusItem: NSStatusItem?
    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Diagnostics: `open -n OneWindow.app --args --dump-windows /path/out.txt` lists the windows
        // the tracker would manage, then quits. Launched via `open` so the app's own grants apply.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--dump-windows"), i + 1 < args.count {
            WindowTracker.dump(to: args[i + 1])
            NSApp.terminate(nil)
            return
        }
        setupMainMenu()
        // `kill`/`pkill` (SIGTERM) would end us without applicationWillTerminate, leaving windows
        // hidden or minimized: restore them first, as on Quit.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.manager.stop() }
            exit(0)
        }
        term.resume()
        sigterm = term
        store.onChange = { [weak self] settings in
            self?.manager.settingsChanged()
            self?.updateStatusItem(settings)
        }
        updateStatusItem(store.settings)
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

    /// Shows or hides the menu-bar icon (Settings › General › Show menu bar icon).
    private func updateStatusItem(_ settings: Settings) {
        if settings.showMenuBarIcon, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "rectangle.leadinghalf.inset.filled", accessibilityDescription: "OneWindow")
            statusItem = item
            rebuildMenu()
        } else if !settings.showMenuBarIcon, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    /// An agent app shows no menu bar, but `NSApp.mainMenu` still supplies key equivalents to
    /// its windows: without one, ⌘W doesn't close Settings and ⌘Q doesn't quit (as in Wicher).
    private func setupMainMenu() {
        let main = NSMenu()
        func submenu(_ menu: NSMenu) { let item = NSMenuItem(); item.submenu = menu; main.addItem(item) }

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit OneWindow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        submenu(appMenu)

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        submenu(fileMenu)

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        submenu(editMenu)

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        submenu(windowMenu)

        NSApp.mainMenu = main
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
