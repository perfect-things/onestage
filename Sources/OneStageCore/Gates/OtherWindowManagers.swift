import AppKit
import Darwin

/// Other window managers that move and resize windows would fight OneStage (Keep maximised puts the
/// active window back after every move). They don't stop it from running: the gate warns, and the
/// user can carry on, which is remembered per app.
enum OtherWindowManagers {
    struct Known: Sendable {
        let name: String
        /// Matched against running apps.
        var bundleIDs: [String] = []
        /// Matched against process names, for command-line ones without an app bundle.
        var process: String?
        /// Moves windows only when the user asks (a shortcut, a gesture, a drag to an edge), as
        /// opposed to a tiling manager that arranges every window by itself.
        var onDemand = true
    }

    static let known: [Known] = [
        Known(name: "Rectangle", bundleIDs: ["com.knollsoft.Rectangle"]),
        Known(name: "Rectangle Pro", bundleIDs: ["com.knollsoft.Hookshot"]),
        Known(name: "Magnet", bundleIDs: ["com.crowdcafe.windowmagnet"]),
        Known(name: "Moom", bundleIDs: ["com.manytricks.Moom"]),
        Known(name: "BetterSnapTool", bundleIDs: ["com.hegenberg.BetterSnapTool"]),
        Known(name: "Divvy", bundleIDs: ["com.mizage.Divvy", "com.mizage.direct.Divvy"]),
        Known(name: "Loop", bundleIDs: ["com.MrKai77.Loop"]),
        Known(name: "Swish", bundleIDs: ["co.highlyopinionated.swish"]),
        Known(name: "Amethyst", bundleIDs: ["com.amethyst.Amethyst"], onDemand: false),
        Known(name: "AeroSpace", bundleIDs: ["bobko.aerospace"], onDemand: false),
        Known(name: "OmniWM", bundleIDs: ["com.barut.OmniWM"], onDemand: false),
        Known(name: "KiwiDesk", bundleIDs: ["com.kiwicanopy.kiwidesk", "org.kiwidesk.KiwiDesk"], onDemand: false),
        Known(name: "yabai", process: "yabai", onDemand: false),
    ]

    private static let ignoredKey = "ignoredWindowManagers"

    /// Names the user chose to run OneStage alongside.
    static var ignored: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: ignoredKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: ignoredKey) }
    }

    /// Whether every one of `names` only moves windows when asked.
    static func allOnDemand(_ names: [String]) -> Bool {
        names.allSatisfy { name in known.first { $0.name == name }?.onDemand ?? false }
    }

    /// Known window managers running now, minus the ignored ones.
    static func running() -> [String] {
        let ignored = ignored
        let candidates = known.filter { !ignored.contains($0.name) }
        guard !candidates.isEmpty else { return [] }
        let bundles = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let wantsProcesses = candidates.contains { $0.process != nil }
        let processes = wantsProcesses ? processNames() : []
        return candidates.filter { k in
            k.bundleIDs.contains(where: bundles.contains) || k.process.map(processes.contains) == true
        }.map(\.name)
    }

    static func isKnown(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return known.contains { $0.bundleIDs.contains(bundleID) }
    }

    /// The names of the user's running processes.
    private static func processNames() -> Set<String> {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var names = Set<String>()
        var buffer = [CChar](repeating: 0, count: 256)
        for pid in pids.prefix(Int(max(filled, 0))) where pid > 0 {
            let length = proc_name(pid, &buffer, UInt32(buffer.count))
            if length > 0 { names.insert(String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)) }
        }
        return names
    }
}
