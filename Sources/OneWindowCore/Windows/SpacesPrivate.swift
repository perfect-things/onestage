import CoreGraphics
import Foundation

/// Which Spaces windows are on, from private window-server calls (as in Wicher). A minimized window,
/// or one whose app is hidden, keeps its Space; a closed window that its app keeps alive is in none.
enum SpacesPrivate {
    private typealias Connection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let functions: (connection: Connection, spaces: CopySpaces, displays: CopyDisplaySpaces)? = {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let connection = dlsym(handle, "CGSMainConnectionID"), let spaces = dlsym(handle, "CGSCopySpacesForWindows"),
              let displays = dlsym(handle, "CGSCopyManagedDisplaySpaces") else { return nil }
        return (unsafeBitCast(connection, to: Connection.self), unsafeBitCast(spaces, to: CopySpaces.self),
                unsafeBitCast(displays, to: CopyDisplaySpaces.self))
    }()

    /// The Spaces a window is on; nil if that can't be told.
    static func spaces(of window: CGWindowID) -> Set<UInt64>? {
        guard let f = functions,
              let spaces = f.spaces(f.connection(), 0x7 /* all Spaces */, [window] as CFArray)?.takeRetainedValue() as? [NSNumber]
        else { return nil }
        return Set(spaces.map(\.uint64Value))
    }

    /// Each display's current Space; nil if that can't be told.
    static func current() -> Set<UInt64>? {
        guard let f = functions, let displays = f.displays(f.connection())?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let ids = displays.compactMap { ($0["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? NSNumber }.map(\.uint64Value)
        return ids.isEmpty ? nil : Set(ids)
    }
}
