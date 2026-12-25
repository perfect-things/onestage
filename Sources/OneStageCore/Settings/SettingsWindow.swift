import AppKit
import ServiceManagement
import SwiftUI

// The Settings window, laid out like Wicher's: a sidebar of panes beside one grouped column,
// in an ordinary resizable titled window. AppKit owns the window and split view; SwiftUI
// draws the contents (rows from `SettingsRows.swift`, shared with Wicher).

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, sidebar, mainWindow, shortcuts, about

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .sidebar: "Sidebar"
        case .mainWindow: "Main Window"
        case .shortcuts: "Shortcuts"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .sidebar: "sidebar.left"
        case .mainWindow: "macwindow"
        case .shortcuts: "keyboard"
        case .about: "info.circle"
        }
    }
}

@MainActor @Observable
final class SettingsModel {
    var pane: SettingsPane = .general { didSet { onPaneChange?(pane) } }
    @ObservationIgnored var onPaneChange: ((SettingsPane) -> Void)?
    let store: SettingsStore

    /// `SMAppService.mainApp.status`, cached: it is an XPC round trip, and the toggle reads it on
    /// every render (as in Wicher). See `refreshLoginItem()`.
    private(set) var loginItemStatus: SMAppService.Status = .notRegistered
    /// Why the last (un)registration failed, until the next attempt.
    private(set) var loginItemError: String?
    @ObservationIgnored private var observer: NSObjectProtocol?

    init(store: SettingsStore) {
        self.store = store
        // Approval happens in System Settings; pick it up when the user comes back.
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLoginItem() }
        }
    }

    func refreshLoginItem() { loginItemStatus = SMAppService.mainApp.status }

    /// Login-item state lives in ServiceManagement, not in Settings. Waiting for approval counts as
    /// on (`register()` succeeded) and `loginItemHint` says what is left to do; a failure snaps
    /// the switch back and says why.
    var openAtLogin: Binding<Bool> {
        Binding(get: { [weak self] in
                    self.map { $0.loginItemStatus == .enabled || $0.loginItemStatus == .requiresApproval } ?? false
                },
                set: { [weak self] on in
                    guard let self else { return }
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        loginItemError = nil
                    } catch {
                        loginItemError = error.localizedDescription
                    }
                    refreshLoginItem()
                })
    }

    var loginItemNeedsApproval: Bool { loginItemStatus == .requiresApproval }

    var loginItemHint: String? {
        if let loginItemError { return "macOS refused the change: \(loginItemError)" }
        if loginItemNeedsApproval { return "Allow OneStage in System Settings › General › Login Items to finish turning this on." }
        return nil
    }

    var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "Version \(short) (\(build))"
    }
}

@MainActor
final class SettingsWindow {
    private var window: NSWindow?
    let model: SettingsModel

    init(store: SettingsStore) { model = SettingsModel(store: store) }

    func show() {
        if window == nil { build() }
        model.refreshLoginItem()
        SelfActivation.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil)
    }

    private func build() {
        let sidebarHost = NSHostingController(rootView: SettingsSidebar(model: model))
        let detailHost = NSHostingController(rootView: SettingsDetail(model: model))
        // The split view and window decide the size; SwiftUI just fills it.
        sidebarHost.sizingOptions = []
        detailHost.sizingOptions = []

        let sidebar = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        sidebar.canCollapse = false
        sidebar.minimumThickness = 170
        sidebar.maximumThickness = 240
        let detail = NSSplitViewItem(viewController: detailHost)
        detail.minimumThickness = 440

        let split = NSSplitViewController()
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(detail)

        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.contentViewController = split
        // No title bar of its own: the sidebar names the pane. The title stays set for the
        // Window menu and Mission Control.
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.contentMinSize = NSSize(width: 620, height: 420)
        win.setContentSize(NSSize(width: 720, height: 520))
        win.isReleasedWhenClosed = false
        win.animationBehavior = .none   // switching to it must be instant
        win.center()
        win.setFrameAutosaveName("OneStageSettings")
        win.autorecalculatesKeyViewLoop = true
        win.title = model.pane.title
        model.onPaneChange = { [weak win] pane in win?.title = pane.title }
        window = win
    }
}

// MARK: - Sidebar and detail (as Wicher's SettingsViews.swift)

/// Plain buttons rather than a selectable `List`: a List's selection is drawn in the accent
/// color, which swallows the accent-colored icons. This draws a neutral highlight instead.
struct SettingsSidebar: View {
    let model: SettingsModel
    @FocusState private var focused: SettingsPane?

    var body: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(SettingsPane.allCases) { pane in
                    Button { model.pane = pane } label: { row(pane) }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .focused($focused, equals: pane)
                        .accessibilityAddTraits(pane == model.pane ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .onChange(of: focused) { old, new in
            if old == nil, let new, new != model.pane { focused = model.pane }
        }
        .onChange(of: model.pane) {
            if focused != nil { focused = model.pane }
        }
    }

    private func row(_ pane: SettingsPane) -> some View {
        HStack(spacing: 10) {
            Image(systemName: pane.symbol)
                .font(.system(size: 15))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)
            Text(pane.title)
                .font(.system(size: 14))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(pane == model.pane ? 0.1 : focused == pane ? 0.05 : 0)))
        .contentShape(Rectangle())
    }
}

struct SettingsDetail: View {
    let model: SettingsModel

    var body: some View {
        Group {
            switch model.pane {
            case .general: GeneralPane(model: model, store: model.store)
            case .sidebar: SidebarPane(store: model.store)
            case .mainWindow: MainWindowPane(store: model.store)
            case .shortcuts: ShortcutsPane(store: model.store)
            case .about: AboutPane(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Panes

struct GeneralPane: View {
    let model: SettingsModel
    @Bindable var store: SettingsStore

    var body: some View {
        SettingsForm {
            SettingsSection {
                SettingToggle("Open at login", hint: model.loginItemHint, isOn: model.openAtLogin)
                if model.loginItemNeedsApproval {
                    HStack {
                        Spacer()
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                LabeledContent {
                    GlassSegmentedControl(accessibilityLabel: "Animations", segments: [
                        .init(value: AnimationSpeed.slow, title: "Slow"),
                        .init(value: .normal, title: "Normal"),
                        .init(value: .fast, title: "Fast"),
                        .init(value: .off, title: "Off"),
                    ], selection: $store.settings.animationSpeed)
                } label: {
                    SettingLabel("Animations", hint: "How windows move between the sidebar and the main area when you switch.")
                }
                SettingToggle("Show menu bar icon",
                              hint: "When it is hidden, open OneStage again (from Finder or Spotlight) to get back to Settings.",
                              isOn: $store.settings.showMenuBarIcon)
            }
        }
    }
}

struct SidebarPane: View {
    @Bindable var store: SettingsStore

    var body: some View {
        let s = store.settings
        SettingsForm {
            SettingsSection {
                LabeledContent {
                    GlassSegmentedControl(accessibilityLabel: "Position", segments: [
                        .init(value: SidebarPosition.left, title: "Left"),
                        .init(value: .right, title: "Right"),
                        .init(value: .top, title: "Top"),
                        .init(value: .bottom, title: "Bottom"),
                        .init(value: .hidden, title: "Off"),
                    ], selection: $store.settings.sidebarPosition)
                } label: {
                    SettingLabel("Position")
                }
                if s.sidebarPosition != .hidden {
                    ValueSlider(title: s.sidebarPosition.isVertical ? "Width" : "Height",
                                value: points($store.settings.sidebarThickness),
                                range: Int(Settings.sidebarThicknessRange.lowerBound)...Int(Settings.sidebarThicknessRange.upperBound),
                                step: 10, unit: "px")
                }
            }

            SettingsSection("Windows") {
                LabeledContent {
                    InsetsField(insets: $store.settings.sidebarPadding)
                } label: {
                    SettingLabel("Padding", hint: "Space between the sidebar's edges and its windows.")
                }
                LabeledContent {
                    NumberField(value: points($store.settings.tileGap))
                } label: {
                    SettingLabel("Gap between windows")
                }
                LabeledContent {
                    GlassSegmentedControl(accessibilityLabel: "Window order", segments: [
                        .init(value: WindowOrdering.stageManager, title: "Stage Manager"),
                        .init(value: .recent, title: "Recent"),
                        .init(value: .manual, title: "Manual"),
                    ], selection: $store.settings.ordering)
                } label: {
                    SettingLabel("Window order",
                                 hint: "Stage Manager: the window you leave takes the place of the one you click, so nothing else moves. Manual: drag windows up and down in the sidebar to order them.")
                }
                SettingToggle("Show the active window",
                              hint: "The active window keeps its place in the sidebar, outlined. Off: only the other windows are shown.",
                              isOn: $store.settings.showActiveInSidebar)
                SettingToggle("Show app icons", isOn: $store.settings.showAppIcons)
                SettingToggle("Show notification badges", isOn: $store.settings.showBadges)
                SettingToggle("Quit app if its last window is closed",
                              hint: "When you use the close button in the sidebar. Finder, menu-bar apps and apps showing a picture-in-picture video stay open.",
                              isOn: $store.settings.quitAppWithLastWindow)
            }
        }
    }
}

struct MainWindowPane: View {
    @Bindable var store: SettingsStore

    var body: some View {
        SettingsForm {
            SettingsSection {
                SettingToggle("Keep maximised", hint: "On: the active window fills the main area and goes back there after you move or resize it. Off: OneStage never moves or resizes windows, grouped ones included; a window dragged out of the sidebar opens where you drop it.", isOn: $store.settings.keepMainWindowMaximised)
                SettingToggle("Switch to the most recent window", hint: "When you close, minimize or hide the active window. Off: the main area stays empty until you pick or open a window.", isOn: $store.settings.switchToRecentWindow)
                LabeledContent {
                    InsetsField(insets: $store.settings.mainMargins)
                } label: {
                    SettingLabel("Margin", hint: "Space around the active window. The margin on the sidebar's side is also the gap to the sidebar; a larger right margin keeps desktop icons reachable.")
                }
                LabeledContent {
                    NumberField(value: points($store.settings.groupGap))
                } label: {
                    SettingLabel("Gap between grouped windows", hint: "To show two windows side by side, drag one from the sidebar onto the main window, or onto another one in the sidebar.")
                }
            }
        }
    }
}

/// A global shortcut for any command that needs nothing picked first (`CommandRegistry.shortcuttable`).
struct ShortcutsPane: View {
    @Bindable var store: SettingsStore

    private static let groups: [(title: String, names: [String])] = [
        ("Palette", ["palette", "activate", "group"]),
        ("Switching", ["focusNext", "focusPrevious", "focusLeft", "focusRight"]),
        ("Groups", ["fullSize", "zoomIn", "zoomOut", "moveLeft", "moveRight", "ungroup"]),
        ("Sidebar", ["moveUp", "moveDown"]),
        ("Windows", ["close"]),
        ("OneStage", ["settings", "pause", "quit"]),
    ]

    var body: some View {
        let specs = CommandRegistry.shortcuttable
        let listed = Set(Self.groups.flatMap(\.names))
        SettingsForm {
            ForEach(Self.groups, id: \.title) { group in
                SettingsSection(group.title) {
                    ForEach(group.names.compactMap { name in specs.first { $0.name == name } }, id: \.name) { row($0) }
                }
            }
            let others = specs.filter { !listed.contains($0.name) }
            if !others.isEmpty {
                SettingsSection("Other") { ForEach(others, id: \.name) { row($0) } }
            }
        }
    }

    private func row(_ spec: CommandSpec) -> some View {
        LabeledContent {
            ShortcutField(combo: store.settings.shortcuts[spec.name], validate: { combo in
                store.settings.shortcuts.first { $0.key != spec.name && $0.value == combo }
                    .flatMap { CommandRegistry.spec(named: $0.key)?.title }.map { "Used by \($0)" }
            }) { store.settings.shortcuts[spec.name] = $0 }
        } label: {
            SettingLabel(spec.title, hint: spec.summary)
        }
    }
}

struct AboutPane: View {
    let model: SettingsModel

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)
            Text("OneStage")
                .font(.system(size: 26, weight: .semibold))
            Text(model.version)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Link(destination: Self.repository) {
                Label { Text("GitHub") } icon: {
                    Image(nsImage: Self.githubMark).resizable().frame(width: 14, height: 14)
                }
            }
            .buttonStyle(.bordered)
            .help(Self.repository.absoluteString)
            .padding(.top, 12)
            howItWorks.padding(.top, 20)
            Spacer()
            Spacer()
        }
        .padding(24)
    }

    static let repository = URL(string: "https://github.com/perfect-things/onestage")!

    /// What isn't visible on screen: the gestures OneStage understands.
    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How it works").font(.headline)
            ForEach(tips, id: \.self) { tip in
                Label { Text(tip).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "circle.fill").font(.system(size: 4)) }
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: 380, alignment: .leading)
    }

    private var tips: [String] { [
        "Click a window in the sidebar to switch to it.",
        "Click the desktop, or the sidebar's empty space, to put the active window away; click again to bring it back.",
        "Drag a window from the sidebar onto the main window, or onto another one in the sidebar, to show two side by side. The button between them splits them again.",
        model.store.settings.shortcuts["fullSize"].map { "Press \($0.displayString) to give the focused window of a pair the whole main area, and again to go back." }
            ?? "Toggle Full Size (give it a shortcut in Settings › Shortcuts) gives the focused window of a pair the whole main area.",
        "Drag a window by its title bar into the sidebar to put it away, or out of a pair.",
    ] }

    /// The GitHub mark (Octicons `mark-github`, MIT) as a template image, as in Wicher.
    static let githubMark: NSImage = {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16">\
            <path d="M8 0c4.42 0 8 3.58 8 8a8.013 8.013 0 0 1-5.45 7.59c-.4.08-.55-.17-.55-.38 0-.27.01-1.13.01-2.2 0-.75-.25-1.23-.54-1.48 1.78-.2 3.65-.88 3.65-3.95 0-.88-.31-1.59-.82-2.15.08-.2.36-1.02-.08-2.12 0 0-.67-.22-2.2.82-.64-.18-1.32-.27-2-.27-.68 0-1.36.09-2 .27-1.53-1.03-2.2-.82-2.2-.82-.44 1.1-.16 1.92-.08 2.12-.51.56-.82 1.28-.82 2.15 0 3.06 1.86 3.75 3.64 3.95-.23.2-.44.55-.51 1.07-.46.21-1.61.55-2.33-.66-.15-.24-.6-.83-1.23-.82-.67.01-.27.38.01.53.34.19.73.9.82 1.13.16.45.68 1.31 2.69.94 0 .67.01 1.3.01 1.49 0 .21-.15.45-.55.38A7.995 7.995 0 0 1 0 8c0-4.42 3.58-8 8-8Z"/>\
            </svg>
            """
        let image = NSImage(data: Data(svg.utf8)) ?? NSImage()
        image.isTemplate = true
        return image
    }()
}

// MARK: - Number inputs

/// A number box with up/down arrows, clamped to `range` (0–100 pt by default).
struct NumberField: View {
    @Binding var value: Int
    var range: ClosedRange<Int> = Int(Settings.spacingRange.lowerBound)...Int(Settings.spacingRange.upperBound)
    var label: String?

    var body: some View {
        HStack(spacing: 4) {
            if let label {
                Text(label).foregroundStyle(.secondary).frame(minWidth: 44, alignment: .trailing)
            }
            TextField(label ?? "", value: clamped, format: .number)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 46)
            Stepper("", value: clamped, in: range)
                .labelsHidden()
        }
    }

    private var clamped: Binding<Int> {
        Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) })
    }
}

/// Four number boxes for the edges: top and bottom, left and right.
struct InsetsField: View {
    @Binding var insets: Insets

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow {
                NumberField(value: points($insets.top), label: "Top")
                NumberField(value: points($insets.bottom), label: "Bottom")
            }
            GridRow {
                NumberField(value: points($insets.left), label: "Left")
                NumberField(value: points($insets.right), label: "Right")
            }
        }
    }
}

/// A Double in points as a whole-number binding.
@MainActor func points(_ value: Binding<Double>) -> Binding<Int> {
    Binding(get: { Int(value.wrappedValue.rounded()) }, set: { value.wrappedValue = Double($0) })
}
