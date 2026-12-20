import AppKit
import SwiftUI

/// Shown at launch while something blocks OneStage (Stage Manager on, permissions missing), or
/// warns about other window managers (also when one starts later). Polls every 2 s while open;
/// closes and calls `onReady` once nothing blocks.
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

    /// For a window manager that started while OneStage runs: warns if it isn't ignored. Nothing
    /// stops meanwhile.
    func warnAboutOtherManagers() {
        guard case .otherManagers = GateState.current() else { return }
        evaluate()
    }

    /// "Continue anyway": remembers the window managers running now, then carries on.
    func ignoreOtherManagers() {
        if case let .otherManagers(names) = model.state { OtherWindowManagers.ignored.formUnion(names) }
        evaluate()
    }

    private func show() {
        if window == nil {
            let host = NSHostingController(rootView: GateView(model: model, onContinue: { [weak self] in self?.ignoreOtherManagers() }))
            host.sizingOptions = .preferredContentSize
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.title = "OneStage"
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                // Closing the gate window without resolving it quits: there is nothing else to show.
                // A warning about other window managers is only a warning: closing it carries on.
                MainActor.assumeIsolated {
                    switch GateState.current() {
                    case .ready: break
                    case .otherManagers: self?.ignoreOtherManagers()
                    default: NSApp.terminate(nil)
                    }
                }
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
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch model.state {
            case .stageManagerOn: stageManager
            case let .needsPermissions(control, screen): permissions(control: control, screen: screen)
            case let .otherManagers(names): otherManagers(names)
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
            Text("OneStage replaces Stage Manager and can't run alongside it. Turn Stage Manager off in Desktop & Dock settings; OneStage starts as soon as it's off.")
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

    private func otherManagers(_ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(names.count == 1 ? "\(names[0]) is running" : "Other window managers are running", systemImage: "exclamationmark.triangle")
                .font(.title2.bold())
            let list = ListFormatter.localizedString(byJoining: names), one = names.count == 1
            Text(OtherWindowManagers.allOnDemand(names)
                 ? "\(list) \(one ? "moves" : "move") windows when you use \(one ? "it" : "them"). That works alongside OneStage, but a window \(one ? "it moves" : "they move") out of the main area is put back there, unless Keep maximised is off."
                 : "\(list) \(one ? "arranges" : "arrange") windows by \(one ? "itself" : "themselves"), and would fight OneStage over where the active window goes. Quit \(one ? "it" : "them") to use OneStage on its own; OneStage carries on as soon as \(one ? "it quits" : "they quit").")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Quit OneStage") { NSApp.terminate(nil) }
                    .buttonStyle(.glass)
                Spacer()
                Button("Continue Anyway", action: onContinue)
                    .buttonStyle(.glassProminent)
            }
            Text("OneStage won't warn about \(names.count == 1 ? "it" : "them") again.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func permissions(control: Bool, screen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("OneStage needs two permissions").font(.title2.bold())
            step(done: control, title: "Control other apps",
                 detail: "To move and resize windows. In Privacy & Security › System & App Protection Override, add OneStage and choose Bypass System Protections. macOS doesn't show a prompt for this one.") {
                Button("Open Privacy & Security") { Permissions.openPrivacySettings(); model.grantedControl = true }
            }
            step(done: screen, title: "Screen Recording",
                 detail: "To show window thumbnails in the sidebar. Nothing is recorded or stored.") {
                Button("Allow…") { Permissions.requestScreenCapture() }
            }
            Text("While OneStage runs, macOS shows an indicator in the menu bar saying an app is controlling other apps.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.glass)
                Spacer()
                // macOS only reports new grants to a fresh process.
                Button("Relaunch OneStage") { Permissions.relaunch() }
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
