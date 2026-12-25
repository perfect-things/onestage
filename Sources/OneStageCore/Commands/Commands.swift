import Foundation

// OneStage's commands, defined once: the CLI, keyboard shortcuts and the command palette all
// go through this registry (`WindowManager+Commands` runs them). Names are the CLI's.

/// What a command does when its window argument is left out.
enum DefaultTarget: Equatable, Sendable {
    /// The command takes no window.
    case none
    /// The active (focused) window: shortcuts and the palette.
    case active
    /// The user picks one: the palette shows a list; the CLI needs the argument.
    case ask
}

struct ArgumentSpec: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case window, index, text }
    let name: String
    let kind: Kind
    var optional = false
}

struct CommandSpec: Equatable, Sendable {
    let name: String
    /// For the palette and help, e.g. "Focus Next".
    var title: String
    let summary: String
    var arguments: [ArgumentSpec] = []
    var defaultTarget: DefaultTarget = .none
    /// Offered to scripts and the CLI. Some palette commands make no sense from outside.
    var external = true
    /// Shown in the palette and assignable to a shortcut.
    var palette = true
}

enum CommandRegistry {
    private static let window = ArgumentSpec(name: "window", kind: .window)
    private static let optionalWindow = ArgumentSpec(name: "window", kind: .window, optional: true)

    static let all: [CommandSpec] = [
        CommandSpec(name: "palette", title: "Show Command Palette",
                    summary: "Opens the palette to search windows and commands; again, closes it.", palette: false),
        CommandSpec(name: "list", title: "List Windows",
                    summary: "Every window and group in the sidebar's order, the active ones included.", palette: false),
        CommandSpec(name: "find", title: "Find…", summary: "The window or group best matching a text, by title or app.",
                    arguments: [ArgumentSpec(name: "query", kind: .text)], palette: false),
        // Not listed in the palette, which lists the windows anyway; its shortcut opens a list of only
        // the windows.
        CommandSpec(name: "activate", title: "Find Window…", summary: "Shows a window, with its group.",
                    arguments: [window], defaultTarget: .ask, palette: false),
        CommandSpec(name: "group", title: "Group With…",
                    summary: "Puts two single windows side by side, the first on the left.",
                    arguments: [window, ArgumentSpec(name: "other", kind: .window)], defaultTarget: .ask),
        CommandSpec(name: "ungroup", title: "Ungroup", summary: "Splits a group into two windows again.",
                    arguments: [optionalWindow], defaultTarget: .active),
        CommandSpec(name: "close", title: "Close Window",
                    summary: "Presses the window's close button, as the sidebar's does (and quits its app, if that's set).",
                    arguments: [optionalWindow], defaultTarget: .active),
        CommandSpec(name: "reorder", title: "Move To…",
                    summary: "Moves a window or group to a place in the sidebar (0 is the top). Switches to the Manual order.",
                    arguments: [window, ArgumentSpec(name: "index", kind: .index)], defaultTarget: .ask, palette: false),
        CommandSpec(name: "fullSize", title: "Toggle Full Size",
                    summary: "Gives the focused window of the active group the whole main area, or puts it back beside the other one."),
        CommandSpec(name: "zoomIn", title: "Zoom In",
                    summary: "Gives a window of a group the whole main area (switching to it first).",
                    arguments: [optionalWindow], defaultTarget: .active),
        CommandSpec(name: "zoomOut", title: "Zoom Out", summary: "Puts a full-size window back beside the other one.",
                    arguments: [optionalWindow], defaultTarget: .active),
        CommandSpec(name: "focusNext", title: "Focus Next", summary: "Shows the next window or group down the sidebar."),
        CommandSpec(name: "focusPrevious", title: "Focus Previous", summary: "Shows the previous window or group up the sidebar."),
        CommandSpec(name: "focusLeft", title: "Focus Left", summary: "Focuses the left window of the active group."),
        CommandSpec(name: "focusRight", title: "Focus Right", summary: "Focuses the right window of the active group."),
        CommandSpec(name: "moveUp", title: "Move Up",
                    summary: "Moves the active window or group up the sidebar. Switches to the Manual order."),
        CommandSpec(name: "moveDown", title: "Move Down",
                    summary: "Moves the active window or group down the sidebar. Switches to the Manual order."),
        CommandSpec(name: "moveLeft", title: "Move Left", summary: "Puts the focused window of the active group on the left."),
        CommandSpec(name: "moveRight", title: "Move Right", summary: "Puts the focused window of the active group on the right."),
        // The menu-bar menu's items; they also work while OneStage is paused.
        CommandSpec(name: "settings", title: "Settings…", summary: "Opens OneStage's Settings."),
        CommandSpec(name: "pause", title: "Pause", summary: "Stops managing windows and restores the ones put away; again, resumes."),
        CommandSpec(name: "quit", title: "Quit OneStage", summary: "Restores the windows put away and quits OneStage."),
    ]

    /// Commands a global shortcut can run: palette commands that need nothing picked (a shortcut for
    /// one that does, such as Group With…, opens the palette's list to pick from), and the palette itself.
    static var shortcuttable: [CommandSpec] {
        all.filter { ($0.palette || $0.name == "palette" || $0.name == "activate") && $0.name != "find"
            && ($0.defaultTarget == .ask || $0.arguments.allSatisfy(\.optional)) }
    }

    static func spec(named name: String) -> CommandSpec? { all.first { $0.name.lowercased() == name.lowercased() } }

    /// The closest command name, for "did you mean".
    static func suggestion(for name: String) -> String? {
        all.compactMap { spec in FuzzyMatcher.match(query: name, candidate: spec.name).map { (spec.name, $0.score) } }
            .max { $0.1 < $1.1 }?.0
    }
}

/// A command and its arguments as given (by the CLI, a shortcut or the palette).
struct CommandRequest: Equatable, Sendable {
    var name: String
    var arguments: [String] = []
}

struct CommandError: Error, Equatable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// A command's arguments, checked against its spec. Windows are window IDs (a group is addressed by
/// either of its windows); a missing optional window means the active one.
struct ParsedCommand: Equatable, Sendable {
    let spec: CommandSpec
    let windows: [UInt32]
    let index: Int?
    let text: String?

    static func parse(_ request: CommandRequest) -> Result<ParsedCommand, CommandError> {
        guard let spec = CommandRegistry.spec(named: request.name) else {
            let hint = CommandRegistry.suggestion(for: request.name).map { " Did you mean \($0)?" } ?? ""
            return .failure(CommandError("Unknown command: \(request.name).\(hint)"))
        }
        let required = spec.arguments.filter { !$0.optional }.count
        guard (required...spec.arguments.count).contains(request.arguments.count) || spec.arguments.last?.kind == .text && request.arguments.count >= required else {
            let usage = ([spec.name] + spec.arguments.map { $0.optional ? "[\($0.name)]" : "<\($0.name)>" }).joined(separator: " ")
            return .failure(CommandError("Usage: \(usage)"))
        }
        var windows: [UInt32] = [], index: Int?, text: String?
        for (i, arg) in spec.arguments.enumerated() where i < request.arguments.count {
            let value = request.arguments[i]
            switch arg.kind {
            case .window:
                guard let id = UInt32(value) else { return .failure(CommandError("Not a window ID: \(value)")) }
                windows.append(id)
            case .index:
                guard let n = Int(value), n >= 0 else { return .failure(CommandError("Not a place (0 or more): \(value)")) }
                index = n
            case .text:
                text = request.arguments[i...].joined(separator: " ")
            }
        }
        return .success(ParsedCommand(spec: spec, windows: windows, index: index, text: text))
    }
}

/// One window or group as `list` and `find` report it.
struct WindowEntry: Codable, Equatable, Sendable {
    /// A window ID; for a group, its left window's.
    let id: UInt32
    let isGroup: Bool
    /// A group's window IDs, left to right.
    let children: [UInt32]
    /// The window's title, or a group's as the sidebar shows it ("Safari + Code").
    let title: String
    /// The app's name (a single window's).
    let app: String?
    let bundleID: String?
    let active: Bool
    /// Where its tile is in the sidebar (0 is the top); nil if it has none (the active one, unless
    /// "Show the active window" is on).
    let position: Int?
}

enum CommandOutput: Equatable, Sendable {
    case done
    case entry(WindowEntry)
    case entries([WindowEntry])
}

enum WindowSearch {
    /// The entry best matching `query` by title or app name; nil if none matches.
    static func best(_ query: String, in entries: [WindowEntry]) -> WindowEntry? {
        entries.compactMap { e -> (WindowEntry, Int)? in
            let scores = [e.title, e.app ?? ""].compactMap { FuzzyMatcher.match(query: query, candidate: $0)?.score }
            return scores.max().map { (e, $0) }
        }.max { a, b in a.1 != b.1 ? a.1 < b.1 : (b.0.position ?? .max) < (a.0.position ?? .max) }?.0
    }
}

/// "Focus next / previous" walks down (or up) the sidebar, wrapping around, whatever the order does to
/// the tiles meanwhile (the user's call).
enum SidebarWalk {
    /// The tile `forward` or back from the active one.
    /// - Parameters:
    ///   - tiles: the sidebar's tiles, top to bottom.
    ///   - active: the active tile, nil if the main area is empty.
    ///   - cursor: where the active tile counts as being when it has no tile of its own.
    static func neighbor(tiles: [UInt32], active: UInt32?, cursor: Int?, forward: Bool) -> UInt32? {
        guard let active else { return forward ? tiles.first : tiles.last }
        var order = tiles
        if !order.contains(active) { order.insert(active, at: min(max(cursor ?? 0, 0), order.count)) }
        guard order.count > 1, let i = order.firstIndex(of: active) else { return nil }
        return order[(i + (forward ? 1 : order.count - 1)) % order.count]
    }

    /// Where the active tile counts as being after a switch to the tile that was at `clicked`, when the
    /// active window has no tile: just below that place. In the Stage Manager order the window left
    /// takes the clicked place; in the Recent order it goes to the top and the tiles above the clicked
    /// one move down one. Either way the tile that was below the clicked one is still at `clicked + 1`.
    static func cursor(afterSwitchTo clicked: Int?, ordering: WindowOrdering) -> Int? {
        guard let clicked, ordering != .manual else { return nil }   // the Manual order has a place for it
        return clicked + 1
    }
}
