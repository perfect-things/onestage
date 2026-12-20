import Foundation

/// The CLI's protocol: one JSON object per line over a UNIX domain socket, one request and one
/// response per connection. Anything that can write to a socket can drive OneStage:
///
///     printf '{"command":"list"}\n' | nc -U ~/Library/Application\ Support/OneStage/OneStage.sock
///
/// Keys are snake_case (`is_group`, `bundle_id`).
enum CommandWire {
    struct Request: Codable, Equatable, Sendable {
        var command: String
        var args: [String]?
    }

    struct Response: Codable, Equatable, Sendable {
        /// "success" or "error".
        var status: String
        var error: String?
        var entry: WindowEntry?
        var entries: [WindowEntry]?

        init(_ result: Result<CommandOutput, CommandError>) {
            switch result {
            case .failure(let e): status = "error"; error = e.message
            case .success(let output):
                status = "success"
                switch output {
                case .done: break
                case .entry(let e): entry = e
                case .entries(let e): entries = e
                }
            }
        }

        var isSuccess: Bool { status == "success" }
    }

    /// `~/Library/Application Support/OneStage/OneStage.sock`; the folder is made if needed.
    static var socketURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("OneStage", isDirectory: true).appendingPathComponent("OneStage.sock")
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    /// One line of JSON, newline included.
    static func line<T: Encodable>(_ value: T) -> Data {
        var data = (try? encoder.encode(value)) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }
}
