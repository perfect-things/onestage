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
