import AppKit
import SwiftUI

/// The Settings window: an ordinary titled window hosting a SwiftUI form. Built against the
/// macOS 27 SDK (see scripts/build.sh), so controls get the system's Liquid Glass look.
@MainActor
final class SettingsWindow {
    private var window: NSWindow?
    private let store: SettingsStore

    init(store: SettingsStore) { self.store = store }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(store: store))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.title = "OneWindow Settings"
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 560, height: 620))
            w.center()
            w.setFrameAutosaveName("OneWindowSettings")
            w.animationBehavior = .none   // switching to it must be instant
            window = w
        }
        SelfActivation.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @Bindable var store: SettingsStore

    var body: some View {
        TabView {
            Tab("Layout", systemImage: "rectangle.split.2x1") { LayoutPane(s: $store.settings) }
            Tab("Sidebar", systemImage: "sidebar.left") { SidebarPane(s: $store.settings) }
            Tab("Behavior", systemImage: "sparkles") { BehaviorPane(s: $store.settings) }
        }
        .frame(minWidth: 520, minHeight: 560)
    }
}

private struct LayoutPane: View {
    @Binding var s: Settings
    var body: some View {
        Form {
            Section("Content area") {
                slider("Gap to sidebar", $s.gap, 0...100)
            }
            Section("Margins around the content area") {
                InsetsEditor(insets: $s.contentMargins, range: 0...400)
            }
            Section("Padding around the window") {
                InsetsEditor(insets: $s.windowPadding, range: 0...Settings.maxPadding)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SidebarPane: View {
    @Binding var s: Settings
    var body: some View {
        Form {
            Section {
                Picker("Position", selection: $s.sidebarPosition) {
                    ForEach(SidebarPosition.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                slider(s.sidebarPosition.isVertical ? "Width" : "Height", $s.sidebarThickness, Settings.thicknessRange)
                slider("Tile spacing", $s.tileSpacing, 0...40)
                slider("Inset from screen edge", $s.sidebarInset, 0...40)
            }
            Section("Windows") {
                Picker("Order", selection: $s.ordering) {
                    Text("Recent").tag(WindowOrdering.recent)
                    Text("Alphabetical").tag(WindowOrdering.alphabetical)
                    Text("Manual").tag(WindowOrdering.manual)
                }
                Toggle("Show app icons", isOn: $s.showAppIcons)
                Toggle("Show notification badges", isOn: $s.showBadges)
            }
        }
        .formStyle(.grouped)
    }
}

private struct BehaviorPane: View {
    @Binding var s: Settings
    var body: some View {
        Form {
            Section {
                Picker("Thumbnails", selection: $s.thumbnailMode) {
                    Text("Refresh on hover").tag(ThumbnailMode.hoverRefresh)
                    Text("Live – low (2 fps)").tag(ThumbnailMode.liveLow)
                    Text("Live – smooth (10 fps)").tag(ThumbnailMode.liveSmooth)
                }
            } footer: {
                Text("Refresh on hover uses no CPU at rest. Live modes cost a little CPU per visible tile. Inactive windows may show their last picture: many apps stop drawing while covered.")
            }
            Section {
                Picker("Animations", selection: $s.animationSpeed) {
                    ForEach(AnimationSpeed.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct InsetsEditor: View {
    @Binding var insets: Insets
    let range: ClosedRange<Double>
    var body: some View {
        slider("Top", $insets.top, range)
        slider("Left", $insets.left, range)
        slider("Bottom", $insets.bottom, range)
        slider("Right", $insets.right, range)
    }
}

@MainActor
private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
    LabeledContent(title) {
        HStack {
            Slider(value: value, in: range, step: 1)
            Text("\(Int(value.wrappedValue)) pt").monospacedDigit().frame(width: 52, alignment: .trailing)
        }
    }
}
