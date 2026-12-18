import AppKit
import SwiftUI

/// Shown at launch while something blocks OneWindow (Stage Manager on, permissions missing).
/// Polls every 2 s while open; closes and calls `onReady` once nothing blocks.
@MainActor
final class GateController {
    private var window: NSWindow?
    private var timer: Timer?
    private let model = GateModel()
    private let onReady: () -> Void

    init(onReady: @escaping () -> Void) { self.onReady = onReady }

    func evaluate() {
        model.state = GateState.current()
        if model.state == .ready { finish(); return }
        show()
    }

    private func show() {
        if window == nil {
            let host = NSHostingController(rootView: GateView(model: model))
            host.sizingOptions = .preferredContentSize
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.title = "OneWindow"
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                // Closing the gate window without resolving it quits: there is nothing else to show.
                MainActor.assumeIsolated { if GateState.current() != .ready { NSApp.terminate(nil) } }
            }
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.model.state = GateState.current()
                    if self.model.state == .ready { self.finish() }
                }
            }
        }
    }

    private func finish() {
        timer?.invalidate(); timer = nil
        window?.orderOut(nil)
        onReady()
    }
}

@MainActor @Observable
final class GateModel {
    var state: GateState = .ready
    /// The user said they granted control; offer the relaunch prominently.
    var grantedControl = false
}

struct GateView: View {
    @Bindable var model: GateModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch model.state {
            case .stageManagerOn: stageManager
            case let .needsPermissions(control, screen): permissions(control: control, screen: screen)
            case .ready: Text("All set.")
            }
        }
        .padding(28)
        .frame(width: 460)
    }

    private var stageManager: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Stage Manager is on", systemImage: "rectangle.stack")
                .font(.title2.bold())
            Text("OneWindow replaces Stage Manager and can't run alongside it. Turn Stage Manager off in Desktop & Dock settings; OneWindow starts as soon as it's off.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Open Desktop & Dock Settings") { StageManager.openSettings() }
                    .buttonStyle(.glassProminent)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.glass)
            }
            ProgressView().controlSize(.small).opacity(0.6)
        }
    }

    private func permissions(control: Bool, screen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("OneWindow needs two permissions").font(.title2.bold())
            step(done: control, title: "Control other apps",
                 detail: "To move and resize windows. In Privacy & Security › System & App Protection Override, add OneWindow and choose Bypass System Protections. macOS doesn't show a prompt for this one.") {
                Button("Open Privacy & Security") { Permissions.openPrivacySettings(); model.grantedControl = true }
            }
            step(done: screen, title: "Screen Recording",
                 detail: "To show window thumbnails in the sidebar. Nothing is recorded or stored.") {
                Button("Allow…") { Permissions.requestScreenCapture() }
            }
            Text("While OneWindow runs, macOS shows an indicator in the menu bar saying an app is controlling other apps.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.glass)
                Spacer()
                // macOS only reports new grants to a fresh process.
                Button("Relaunch OneWindow") { Permissions.relaunch() }
                    .buttonStyle(.glassProminent)
            }
        }
    }

    private func step(done: Bool, title: String, detail: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(done ? .green : .secondary)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !done { action().buttonStyle(.glass) }
            }
        }
    }
}
