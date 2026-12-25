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
    /// The CLI's socket (`onestage <command>`).
    private lazy var commandServer = CommandServer { [weak self] request in
        guard let self else { return .failure(CommandError("OneStage is quitting.")) }
        return await self.manager.perform(request)
    }
    /// The registered shortcuts, by command name, with their hot-key ids.
    private var hotKeys: [String: (combo: HotKeyCombo, id: UInt32?)] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Diagnostics: `open -n OneStage.app --args --dump-windows /path/out.txt` lists the windows
        // the tracker would manage, then quits. Launched via `open` so the app's own grants apply.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--dump-windows"), i + 1 < args.count {
            WindowTracker.dump(to: args[i + 1])
            NSApp.terminate(nil)
            return
        }
        SingleInstance.waitForOthers { [weak self] in self?.launch() }
    }

    private func launch() {
        manager.appCommands = [
            "settings": { [weak self] in self?.openSettings() },
            "pause": { [weak self] in self?.togglePause() },
            // A moment later, so the CLI gets its answer first.
            "quit": { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { NSApp.terminate(nil) } },
        ]
        commandServer.start()
        DistributedNotificationCenter.default().addObserver(forName: SingleInstance.showSettings, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsWindow.show() }
        }
        // A window manager started later is warned about too.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self, self.manager.isRunning, OtherWindowManagers.isKnown(bundleID: app?.bundleIdentifier) else { return }
                self.gate.warnAboutOtherManagers()
            }
        }
        setupMainMenu()
        // `kill`/`pkill` (SIGTERM) would end us without applicationWillTerminate, leaving windows
        // hidden or minimized: restore them first, as on Quit.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.commandServer.stop(); self?.manager.stop() }
            exit(0)
        }
        term.resume()
        sigterm = term
        store.onChange = { [weak self] settings in
            self?.manager.settingsChanged()
            self?.updateStatusItem(settings)
            self?.updateHotKeys(settings)
        }
        updateStatusItem(store.settings)
        updateHotKeys(store.settings)
        gate.evaluate()
    }

    /// Put back the windows OneStage hid or minimized.
    func applicationWillTerminate(_ notification: Notification) {
        commandServer.stop()
        manager.stop()
    }

    /// Reopening the app (Finder, Spotlight) opens Settings: there is no main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return false
    }

    /// Registers each command's shortcut (Settings › Shortcuts), again when they change. A press runs
    /// the command as the CLI would; one that can't run now beeps.
    private func updateHotKeys(_ settings: Settings) {
        let wanted = settings.shortcuts.filter { CommandRegistry.spec(named: $0.key) != nil }
        for (name, registered) in hotKeys where wanted[name] != registered.combo {
            if let id = registered.id { HotKeyCenter.shared.unregister(id) }
            hotKeys[name] = nil
        }
        for (name, combo) in wanted where hotKeys[name] == nil {
            let id = HotKeyCenter.shared.register(combo) { [weak self] pressed in
                guard pressed, let self else { return }
                // One that needs a window picked opens the palette's list.
                if let spec = CommandRegistry.spec(named: name), spec.defaultTarget == .ask {
                    self.manager.palette.show(picking: spec)
                    return
                }
                Task {
                    if case .failure(let e) = await self.manager.perform(CommandRequest(name: name)) {
                        perfLog.notice("shortcut for \(name, privacy: .public): \(e.message, privacy: .public)")
                        NSSound.beep()
                    }
                }
            }
            hotKeys[name] = (combo, id)
        }
    }

    /// Shows or hides the menu-bar icon (Settings › General › Show menu bar icon).
    private func updateStatusItem(_ settings: Settings) {
        if settings.showMenuBarIcon, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "rectangle.leadinghalf.inset.filled", accessibilityDescription: "OneStage")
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
        appMenu.addItem(withTitle: "Quit OneStage", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
        menu.addItem(withTitle: "Command Palette…", action: #selector(openPalette), keyEquivalent: "").target = self
        menu.addItem(withTitle: manager.isRunning ? "Pause" : "Resume", action: #selector(togglePause), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit OneStage", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem?.menu = menu
        // Paused (or held at a gate) shows as a dimmed icon.
        statusItem?.button?.appearsDisabled = !manager.isRunning
    }

    @objc private func openSettings() { settingsWindow.show() }
    @objc private func openPalette() { manager.palette.show() }

    @objc private func togglePause() {
        if manager.isRunning { manager.stop() } else { gate.evaluate() }
        rebuildMenu()
    }
}

public enum OneStageApp {
    @MainActor public static func run() {
        let app = NSApplication.shared
        let delegate = AppController()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
