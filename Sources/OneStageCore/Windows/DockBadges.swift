import AppKit
import ApplicationServices

/// The Dock's notification badges ("3", "!", "" for a dot), by bundle ID. Reading copied from Wicher.
///
/// No public API reads another app's badge, but the Dock's Accessibility tree has it: each
/// application item carries an `AXStatusLabel` next to its `AXURL`. The Dock posts no notification
/// when a badge changes, so it is asked every few seconds, off the main thread. If a future macOS
/// drops the attribute, there are simply no badges.
@MainActor
final class DockBadges {
    /// Called when any badge changed.
    var onChange: (() -> Void)?
    private(set) var badges: [String: String] = [:]
    private var polling: Task<Void, Never>?
    private static let interval: Duration = .seconds(3)

    /// Reads now and then regularly, while `isWanted` says so.
    func start(while isWanted: @escaping @MainActor () -> Bool) {
        stop()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                if isWanted() {
                    let read = await Task.detached(priority: .utility) { Self.read() }.value
                    guard let self, !Task.isCancelled else { return }
                    if let read, read != badges { badges = read; onChange?() }
                }
                try? await Task.sleep(for: Self.interval, tolerance: .seconds(1))
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
    }

    // MARK: - Reading

    /// One Dock item as read; any part may be missing.
    struct Item: Equatable, Sendable {
        var subrole: String?
        var url: URL?
        var label: String?
    }

    /// Badges by bundle ID: application items with a label (an empty one is a badge too, a dot).
    nonisolated static func badges(from items: [Item], bundleID: (URL) -> String?) -> [String: String] {
        var badges: [String: String] = [:]
        for item in items where item.subrole == "AXApplicationDockItem" {
            guard let label = item.label, let url = item.url, let id = bundleID(url) else { continue }
            badges[id] = label
        }
        return badges
    }

    /// nil if the Dock isn't running or doesn't answer: the badges known so far then stay.
    private nonisolated static func read() -> [String: String]? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let app = AX.app(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let lists: [AXUIElement] = AX.value(app, kAXChildrenAttribute) else { return nil }
        var items: [Item] = []
        for list in lists {
            for element in AX.value(list, kAXChildrenAttribute) ?? [AXUIElement]() {
                var values: CFArray?
                let attributes = [kAXSubroleAttribute, kAXURLAttribute, "AXStatusLabel"] as CFArray
                guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values) == .success,
                      let values = values as? [Any], values.count == 3 else { continue }
                items.append(Item(subrole: values[0] as? String, url: values[1] as? URL, label: values[2] as? String))
            }
        }
        return badges(from: items) { Bundle(url: $0)?.bundleIdentifier }
    }
}
