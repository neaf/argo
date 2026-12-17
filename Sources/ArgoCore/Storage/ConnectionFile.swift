import Foundation

/// How Argo reaches Slack, as the person set it up. Saved on the Mac, never in the code.
/// Only an MCP gateway for now; another kind would be a new case.
public enum Connection: Codable, Equatable, Sendable {
    case gateway(URL)

    /// The key in `connection.json` keeps the name earlier builds wrote, so saved files still
    /// read (docs/Data files.md "Connection").
    enum CodingKeys: String, CodingKey {
        case gateway = "companyGateway"
    }

    public var endpoint: URL {
        switch self {
        case .gateway(let url): url
        }
    }

    /// The host, as the setup card and the menu name it.
    public var host: String { endpoint.host ?? endpoint.absoluteString }
}

/// `connection.json` (docs/Data files.md "Connection"), next to state.json; argo-probe reads it
/// too. The path comes from `ArgoPaths`; there is no default, so tests never reach the real file.
public struct ConnectionFile: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// The saved connection, or nil when there is no file. A file that exists but cannot be read
    /// or decoded throws, so the caller can say so instead of treating it as a first launch.
    public func load() throws -> Connection? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw StorageError.io("can't read connection.json") }
        do { return try JSONDecoder().decode(Connection.self, from: data) } catch {
            throw StorageError.io("connection.json is damaged")
        }
    }

    public func save(_ connection: Connection) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(connection).write(to: url, options: .atomic)
    }
}
