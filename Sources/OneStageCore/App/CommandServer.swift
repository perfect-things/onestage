import Darwin
import Foundation

/// Listens on `CommandWire.socketURL` for the CLI (and scripts): one request line in, one response
/// line out, per connection. Sockets are read and written on a background queue; the command runs
/// on the main actor. The socket is the user's alone (mode 0600, in their own Application Support).
final class CommandServer: @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (CommandRequest) async -> Result<CommandOutput, CommandError>

    private let queue = DispatchQueue(label: "dev.onestage.commands")
    private let handler: Handler
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    private let path: String

    init(path: String = CommandWire.socketURL.path, handler: @escaping Handler) {
        self.handler = handler
        self.path = path
    }

    /// Starts listening; false (and logged) if the socket can't be made.
    @discardableResult
    func start() -> Bool {
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
        unlink(path)   // left by a run that crashed; only one OneStage runs (`SingleInstance`)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return fail("socket") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return fail("path too long") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in bytes.withUnsafeBytes { raw.copyMemory(from: $0) } }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else { close(fd); return fail("bind/listen") }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        listener = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.accept() }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
        perfLog.notice("listening for commands at \(self.path, privacy: .public)")
        return true
    }

    func stop() {
        source?.cancel()
        source = nil
        unlink(path)
    }

    private func fail(_ what: String) -> Bool {
        perfLog.error("command socket: \(what, privacy: .public) failed (errno \(errno))")
        return false
    }

    private func accept() {
        while true {
            let client = Darwin.accept(listener, nil, nil)
            guard client >= 0 else { return }   // EAGAIN: nothing more waiting
            // The listener is non-blocking, and macOS passes that on to accepted sockets: a read
            // would then find nothing yet and give up.
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            // A client that sends nothing mustn't hold the queue.
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var nosigpipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
            serve(client)
        }
    }

    private func serve(_ client: Int32) {
        guard let line = Self.readLine(client) else { close(client); return }
        let request: CommandRequest
        do {
            let wire = try CommandWire.decoder.decode(CommandWire.Request.self, from: line)
            request = CommandRequest(name: wire.command, arguments: wire.args ?? [])
        } catch {
            respond(client, .failure(CommandError("Not a command: send {\"command\": \"…\", \"args\": […]} on one line.")))
            return
        }
        let handler = handler
        Task { @MainActor in
            let result = await handler(request)
            self.queue.async { self.respond(client, result) }
        }
    }

    private func respond(_ client: Int32, _ result: Result<CommandOutput, CommandError>) {
        let data = CommandWire.line(CommandWire.Response(result))
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(client, raw.baseAddress! + sent, raw.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
        close(client)
    }

    /// Reads up to the first newline (at most 64 KB).
    static func readLine(_ fd: Int32) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 65_536 {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            data.append(contentsOf: buffer[0..<n])
            if let i = data.firstIndex(of: 0x0A) { return data.prefix(upTo: i) }
        }
        return data.isEmpty ? nil : data
    }
}
