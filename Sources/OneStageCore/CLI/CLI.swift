import Darwin
import Foundation

/// The same binary is the app and its CLI: `onestage <command> [args…]` sends the command to the
/// running app and prints the answer; with no command it runs the app.
///
/// Output: plain text, one tab-separated line per window (`--json` for JSON, indented on a
/// terminal). Exit code 0 on success, 1 on error; errors go to stderr.
public enum OneStageCLI {
    /// Handles the command line if it asks for the CLI (a command, `help`, `--version`), then exits.
    /// Returns without doing anything when it should run the app (no arguments, or the app's own
    /// flags such as `--dump-windows`).
    public static func runIfRequested(_ arguments: [String] = CommandLine.arguments) {
        guard let invocation = Invocation(arguments) else { return }
        let (output, code) = run(invocation)
        if !output.out.isEmpty { FileHandle.standardOutput.write(Data((output.out + "\n").utf8)) }
        if !output.err.isEmpty { FileHandle.standardError.write(Data((output.err + "\n").utf8)) }
        exit(code)
    }

    struct Output: Equatable { var out = "", err = "" }

    /// What the command line asks for.
    struct Invocation: Equatable {
        enum Kind: Equatable { case help(String?), version, command(CommandRequest) }
        var kind: Kind
        var json = false

        /// nil when the app should run instead.
        init?(_ arguments: [String]) {
            var args = Array(arguments.dropFirst())
            json = args.contains("--json")
            args.removeAll { $0 == "--json" }
            guard let first = args.first else { return nil }
            switch first {
            case "help", "--help", "-h": kind = .help(args.dropFirst().first)
            case "--version", "-v", "version": kind = .version
            case let flag where flag.hasPrefix("-"): return nil   // the app's own flags (`--dump-windows`)
            default: kind = .command(CommandRequest(name: first, arguments: Array(args.dropFirst())))
            }
        }
    }

    static func run(_ invocation: Invocation) -> (Output, Int32) {
        switch invocation.kind {
        case .version:
            return (Output(out: "OneStage \(version)"), 0)
        case .help(let name):
            guard let name else { return (Output(out: help), 0) }
            guard let spec = CommandRegistry.spec(named: name), spec.external else {
                let hint = CommandRegistry.suggestion(for: name).map { " Did you mean \($0)?" } ?? ""
                return (Output(err: "Unknown command: \(name).\(hint)"), 1)
            }
            return (Output(out: "\(usage(spec))\n  \(spec.summary)"), 0)
        case .command(let request):
            // Usage errors are answered here, without the app.
            if case .failure(let e) = ParsedCommand.parse(request) { return (Output(err: e.message), 1) }
            switch send(CommandWire.Request(command: request.name, args: request.arguments)) {
            case .failure(let e): return (Output(err: e.message), 1)
            case .success(let response):
                guard response.isSuccess else { return (Output(err: response.error ?? "Failed."), 1) }
                return (Output(out: format(response, json: invocation.json, pretty: isatty(STDOUT_FILENO) == 1)), 0)
            }
        }
    }

    // MARK: - Talking to the app

    static func send(_ request: CommandWire.Request, to path: String = CommandWire.socketURL.path) -> Result<CommandWire.Response, CommandError> {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failure(CommandError("Can't open a socket.")) }
        defer { close(fd) }
        var nosigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { return .failure(CommandError("Socket path too long.")) }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in bytes.withUnsafeBytes { raw.copyMemory(from: $0) } }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return .failure(CommandError("OneStage isn't running.")) }
        let data = CommandWire.line(request)
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
        guard written == data.count, let line = CommandServer.readLine(fd),
              let response = try? CommandWire.decoder.decode(CommandWire.Response.self, from: line) else {
            return .failure(CommandError("OneStage didn't answer."))
        }
        return .success(response)
    }

    // MARK: - Text

    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    static func usage(_ spec: CommandSpec) -> String {
        (["onestage", spec.name] + spec.arguments.map { $0.optional ? "[\($0.name)]" : "<\($0.name)>" }).joined(separator: " ")
    }

    static var help: String {
        let external = CommandRegistry.all.filter(\.external)
        let width = external.map { usage($0).count }.max() ?? 0
        let lines = external.map { usage($0).padding(toLength: width, withPad: " ", startingAt: 0) + "  " + $0.summary }
        return """
            Usage: onestage <command> [args…] [--json]

            Windows are window IDs from `onestage list`; a group is addressed by either of its windows.
            A [window] left out means the active one.

            \(lines.joined(separator: "\n"))

            onestage help <command>   one command's arguments
            onestage --version        this copy's version
            """
    }

    /// Plain text: one tab-separated line per window: id, `*` if active, the group's window IDs (or
    /// `-`), app, title. JSON with `--json`.
    static func format(_ response: CommandWire.Response, json: Bool, pretty: Bool) -> String {
        let entries = response.entries ?? response.entry.map { [$0] }
        guard let entries else { return "" }
        if json {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.outputFormatting = pretty ? [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted] : [.sortedKeys, .withoutEscapingSlashes]
            let data: Data? = response.entry != nil ? try? encoder.encode(response.entry) : try? encoder.encode(entries)
            return data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        return entries.map { e in
            [String(e.id), e.active ? "*" : "-", e.isGroup ? e.children.map(String.init).joined(separator: ",") : "-",
             e.app ?? "-", e.title].joined(separator: "\t")
        }.joined(separator: "\n")
    }
}
