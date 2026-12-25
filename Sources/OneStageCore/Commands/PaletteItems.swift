import Foundation

/// What the command palette lists and how it filters, apart from AppKit, so it can be tested.
enum PaletteItem: Identifiable, Equatable {
    case window(WindowEntry)
    case command(CommandSpec)
    /// A line that explains why nothing can be picked (Group With… beside a group).
    case note(String)

    var id: String {
        switch self {
        case .window(let e): "w\(e.id)"
        case .command(let c): "c\(c.name)"
        case .note(let text): "n\(text)"
        }
    }

    var title: String {
        switch self {
        case .window(let e): e.title
        case .command(let c): c.title
        case .note(let text): text
        }
    }
}

enum PaletteMode: Equatable {
    /// Windows and commands.
    case root
    /// A window to pick for a command that needs one (Activate…, Group With…).
    case pick(CommandSpec)
}

enum PaletteItems {
    /// The commands the palette offers. Pause reads "Resume" while OneStage is paused.
    static func commands(paused: Bool = false) -> [CommandSpec] {
        CommandRegistry.all.filter(\.palette).map { spec in
            var spec = spec
            if paused, spec.name == "pause" { spec.title = "Resume" }
            return spec
        }
    }

    /// The items for `query`: with no query, the windows (the active one last) then the commands; with
    /// one, both kinds by how well they match, best first.
    static func items(_ query: String, mode: PaletteMode, entries: [WindowEntry], paused: Bool = false) -> [PaletteItem] {
        let candidates: [PaletteItem]
        switch mode {
        case .root:
            let windows = entries.filter { !$0.active } + entries.filter(\.active)
            candidates = windows.map(PaletteItem.window) + commands(paused: paused).map(PaletteItem.command)
        case .pick(let spec):
            switch pickable(for: spec, in: entries) {
            case .success(let windows): candidates = windows.map(PaletteItem.window)
            case .failure(let reason): return [.note(reason.message)]
            }
        }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return candidates }
        return candidates.compactMap { item -> (PaletteItem, Int)? in
            let texts: [String] = switch item {
            case .window(let e): [e.title, e.app ?? ""]
            case .command(let c): [c.title, c.name]
            case .note: []
            }
            return texts.compactMap { FuzzyMatcher.match(query: q, candidate: $0)?.score }.max().map { (item, $0) }
        }
        .enumerated()
        .sorted { a, b in a.element.1 != b.element.1 ? a.element.1 > b.element.1 : a.offset < b.offset }
        .map(\.element.0)
    }

    /// The windows a picking command can take: Activate… any but the active one; Group With… single
    /// windows other than the active one, which must be on its own (it goes on the left).
    static func pickable(for spec: CommandSpec, in entries: [WindowEntry]) -> Result<[WindowEntry], CommandError> {
        switch spec.name {
        case "group":
            guard let active = entries.first(where: \.active) else { return .failure(CommandError("No window is active to group with.")) }
            guard !active.isGroup else { return .failure(CommandError("The active window is in a group already. Ungroup it first.")) }
            let others = entries.filter { !$0.active && !$0.isGroup }
            return others.isEmpty ? .failure(CommandError("There is no other single window.")) : .success(others)
        default:
            return .success(entries.filter { !$0.active })
        }
    }

    /// The selection moved by `delta`, wrapping around.
    static func move(_ selection: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((selection + delta) % count + count) % count
    }
}
