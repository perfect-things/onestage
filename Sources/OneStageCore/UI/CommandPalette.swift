import AppKit
import SwiftUI

/// The command palette: a search field over the windows and the commands (`PaletteItems`). Enter
/// runs the selected one; a command that needs a window (Activate…, Group With…) lists them to pick
/// from. Esc goes back, or closes.
///
/// A non-activating panel, like Spotlight: it takes the keyboard without making OneStage the active
/// app, so the window you were in keeps its place and gets the keyboard back when it closes.
@MainActor
final class CommandPalette {
    private weak var manager: WindowManager?
    private let model = PaletteModel()
    private var panel: PalettePanel?
    private var resignObserver: NSObjectProtocol?

    init(manager: WindowManager) {
        self.manager = manager
        model.onRun = { [weak self] item in self?.run(item) }
        model.onClose = { [weak self] in self?.close() }
    }

    var isOpen: Bool { panel?.isVisible == true }

    /// Opens the palette, or its list of windows for `spec` (a shortcut for Group With…).
    func show(picking spec: CommandSpec? = nil) {
        guard let manager else { return }
        model.entries = manager.entries()
        model.paused = !manager.isRunning
        model.shortcuts = manager.store.settings.shortcuts
        model.icon = { [weak manager] id in manager?.tracker.windows[id].flatMap { AppIcons.icon(for: $0.pid) } }
        model.reset(mode: spec.map(PaletteMode.pick) ?? .root)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if let screen = ScreenGeometry.primary {
            let size = CGSize(width: 620, height: 420)
            let f = screen.visibleFrame
            panel.setFrame(CGRect(x: f.midX - size.width / 2, y: f.maxY - size.height - f.height * 0.18, width: size.width, height: size.height), display: false)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()   // from the rounded content, not the square window
    }

    func close() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> PalettePanel {
        let panel = PalettePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: true)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 3)   // above the sidebar and flights
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // The window is square; only its rounded content may show, or its corners (and the shadow
        // drawn from them) stick out around the glass.
        let host = NSHostingView(rootView: PaletteView(model: model))
        host.wantsLayer = true
        host.layer?.cornerRadius = PaletteView.cornerRadius
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        panel.contentView = host
        // A click elsewhere closes it.
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        return panel
    }

    private func run(_ item: PaletteItem) {
        guard let manager else { return }
        switch (item, model.mode) {
        case (.note, _):
            NSSound.beep()
        case (.command(let spec), .root) where spec.defaultTarget == .ask:
            model.reset(mode: .pick(spec))
        case (.command(let spec), _):
            close()
            perform(CommandRequest(name: spec.name), manager)
        case (.window(let entry), .root):
            close()
            perform(CommandRequest(name: "activate", arguments: [String(entry.id)]), manager)
        case (.window(let entry), .pick(let spec)):
            close()
            var args = [String(entry.id)]
            if spec.name == "group", let active = model.entries.first(where: \.active) { args.insert(String(active.id), at: 0) }
            perform(CommandRequest(name: spec.name, arguments: args), manager)
        }
    }

    private func perform(_ request: CommandRequest, _ manager: WindowManager) {
        Task {
            if case .failure(let e) = await manager.perform(request) {
                perfLog.notice("palette \(request.name, privacy: .public): \(e.message, privacy: .public)")
                NSSound.beep()
            }
        }
    }
}

/// Borderless panels don't take the keyboard unless they say so.
private final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor @Observable
final class PaletteModel {
    /// The search field writes its text back on key presses even when it hasn't changed; refreshing
    /// then put the selection back at the top, so Enter after the arrow keys ran the first item.
    var query = "" { didSet { if query != oldValue { refresh() } } }
    private(set) var mode: PaletteMode = .root
    private(set) var items: [PaletteItem] = []
    var selection = 0
    var entries: [WindowEntry] = []
    var paused = false
    var shortcuts: [String: HotKeyCombo] = [:]
    @ObservationIgnored var icon: (UInt32) -> NSImage? = { _ in nil }
    @ObservationIgnored var onRun: (PaletteItem) -> Void = { _ in }
    @ObservationIgnored var onClose: () -> Void = {}
    /// Bumped on every opening, so the view puts the keyboard back in the search field.
    private(set) var generation = 0

    func reset(mode: PaletteMode) {
        self.mode = mode
        query = ""
        refresh()
        generation += 1
    }

    private func refresh() {
        items = PaletteItems.items(query, mode: mode, entries: entries, paused: paused)
        selection = 0
    }

    var prompt: String { mode == .root ? "Search windows and commands" : "Search windows" }

    /// What a list of windows is for, shown above it; nil for the main list.
    var heading: String? {
        guard case .pick(let spec) = mode else { return nil }
        if spec.name == "group", let active = entries.first(where: \.active) { return "Group “\(active.title)” with…" }
        return spec.title
    }

    func move(_ delta: Int) { selection = PaletteItems.move(selection, by: delta, count: items.count) }

    func runSelection() {
        guard items.indices.contains(selection) else { NSSound.beep(); return }
        onRun(items[selection])
    }

    /// Esc: back from a list of windows to everything, else close.
    func escape() {
        if case .pick = mode { reset(mode: .root) } else { onClose() }
    }
}

struct PaletteView: View {
    static let cornerRadius: CGFloat = 18
    @Bindable var model: PaletteModel
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let heading = model.heading {
                HStack(spacing: 8) {
                    Button { model.escape() } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.borderless)
                        .help("Back (Esc)")
                    Text(heading).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("Esc to go back").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(model.prompt, text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20))
                    .focused($searching)
                    .onSubmit { model.runSelection() }
                    .onKeyPress(.upArrow) { model.move(-1); return .handled }
                    .onKeyPress(.downArrow) { model.move(1); return .handled }
                    .onExitCommand { model.escape() }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            Divider()
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                            row(item, selected: index == model.selection)
                                .id(item.id)
                                .contentShape(Rectangle())
                                .onTapGesture { model.selection = index; model.runSelection() }
                        }
                    }
                    .padding(6)
                }
                .onChange(of: model.selection) { _, new in
                    guard model.items.indices.contains(new) else { return }
                    scroller.scrollTo(model.items[new].id)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .onExitCommand { model.escape() }   // also when the field has lost the keyboard
        .onAppear { searching = true }
        .onChange(of: model.generation) { searching = true }
    }

    @ViewBuilder
    private func row(_ item: PaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            switch item {
            case .window(let e):
                Group {
                    if let image = model.icon(e.children.first ?? e.id) { Image(nsImage: image).resizable() } else { Image(systemName: "macwindow") }
                }
                .frame(width: 22, height: 22)
                Text(e.title).lineLimit(1)
                if let app = e.app, app != e.title { Text(app).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if e.active { Text("Active").font(.caption).foregroundStyle(.secondary) }
            case .command(let c):
                Image(systemName: "command").frame(width: 22, height: 22).foregroundStyle(.secondary)
                Text(c.title).lineLimit(1)
                Spacer()
                if let combo = model.shortcuts[c.name] { Text(combo.displayString).font(.callout.monospaced()).foregroundStyle(.secondary) }
            case .note(let text):
                Image(systemName: "info.circle").frame(width: 22, height: 22).foregroundStyle(.secondary)
                Text(text).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(selected ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 8))
    }
}
