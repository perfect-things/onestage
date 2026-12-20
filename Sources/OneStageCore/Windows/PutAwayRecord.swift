import Foundation

/// What OneStage hid or put away, saved as it changes, so a run that ended without restoring it
/// (a crash, `kill -9`) can be undone by the next one: that run takes the still-valid entries
/// over, and puts them back on Pause or Quit like its own.
struct PutAwayRecord: Codable, Equatable {
    /// Hidden apps by process ID, with their bundle ID: a process ID can be reused by another app.
    var apps: [Int32: String] = [:]
    /// Windows put away on their own (minimized, or ordered out).
    var windows: Set<UInt32> = []

    var isEmpty: Bool { apps.isEmpty && windows.isEmpty }

    /// The entries that still mean something: apps still running under the same process ID, and
    /// windows that still exist.
    func stillValid(running: [Int32: String], windows existing: Set<UInt32>) -> PutAwayRecord {
        PutAwayRecord(apps: apps.filter { running[$0.key] == $0.value }, windows: windows.intersection(existing))
    }

    static let key = "putAway.v1"

    static func load(_ defaults: UserDefaults = .standard) -> PutAwayRecord {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PutAwayRecord.self, from: $0) } ?? PutAwayRecord()
    }

    func save(_ defaults: UserDefaults = .standard) {
        if isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(try? JSONEncoder().encode(self), forKey: Self.key) }
    }
}

/// The apps OneStage hid and the windows it put away on their own, which Pause and Quit put back.
/// Every change is saved as a `PutAwayRecord`, at most once per run-loop turn: a switch changes it
/// several times, and the click path mustn't pay for each.
@MainActor
final class PutAwayLedger {
    private(set) var hiddenApps: [pid_t: String] = [:]
    private(set) var windows = Set<UInt32>()
    private let defaults: UserDefaults
    private var saveScheduled = false

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var record: PutAwayRecord { PutAwayRecord(apps: hiddenApps, windows: windows) }

    func hidApp(_ pid: pid_t, bundleID: String?) { change { hiddenApps[pid] = bundleID ?? "" } }
    func putAway(_ id: UInt32) { change { windows.insert(id) } }
    /// `id` (of app `pid`) is shown again: neither is OneStage's to put back any more.
    func shown(_ id: UInt32, pid: pid_t?) {
        change {
            if let pid { hiddenApps[pid] = nil }
            windows.remove(id)
        }
    }

    /// Takes over the still-valid part of what a run that ended without restoring it (a crash)
    /// left behind. Call before anything is hidden, so the saved record holds only that run's.
    @discardableResult
    func adoptPrevious(running: [Int32: String], windows existing: Set<UInt32>) -> PutAwayRecord {
        let valid = PutAwayRecord.load(defaults).stillValid(running: running, windows: existing)
        change {
            hiddenApps.merge(valid.apps) { mine, _ in mine }
            windows.formUnion(valid.windows)
        }
        return valid
    }

    /// Hands everything back for restoring and forgets it; saved at once (the app may be quitting).
    func takeAll() -> PutAwayRecord {
        let all = record
        hiddenApps = [:]; windows = []
        save()
        return all
    }

    private func change(_ body: () -> Void) {
        let before = record
        body()
        guard record != before, !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.save() }
        }
    }

    /// Writes the record now (also flushes a scheduled save).
    func save() {
        saveScheduled = false
        record.save(defaults)
    }
}
