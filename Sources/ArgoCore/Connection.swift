import Foundation

/// How Argo reaches Slack, as the person set it up. Saved on the Mac, never in the code (R20).
/// Only a company MCP gateway for now (D-setup-7); another kind would be a new case.
public enum Connection: Codable, Equatable, Sendable {
    case companyGateway(URL)

    public var endpoint: URL {
        switch self {
        case .companyGateway(let url): url
        }
    }

    /// The host, as the setup card and the menu name it.
    public var host: String { endpoint.host ?? endpoint.absoluteString }
}

/// `~/Library/Application Support/Argo/connection.json`, next to state.json (argo-probe reads it too).
public struct ConnectionStore: Sendable {
    public let url: URL

    public init(url: URL = ConnectionStore.defaultURL) { self.url = url }

    public static var defaultURL: URL {
        Store.defaultURL.deletingLastPathComponent().appendingPathComponent("connection.json")
    }

    public func load() -> Connection? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Connection.self, from: data)
    }

    public func save(_ connection: Connection) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(connection).write(to: url, options: .atomic)
    }

    /// The saved connection; else, for a login saved by a build from before setup existed, the
    /// gateway that login belongs to, saved so setup never shows for that person.
    public func loadOrMigrate(credentials: () -> Credentials?) -> Connection? {
        if let saved = load() { return saved }
        guard let creds = credentials(), let endpoint = Self.legacyEndpoint(creds) else { return nil }
        let connection = Connection.companyGateway(endpoint)
        try? save(connection)
        return connection
    }

    /// Builds from before setup saved no address with the login. Their gateway was its own
    /// authorization server, so the token endpoint's origin is the gateway, and the MCP endpoint
    /// sat at the usual `/mcp`. Logins that name their address (`resource`) are not legacy: they
    /// come from a setup that did not finish, which runs again.
    static func legacyEndpoint(_ creds: Credentials) -> URL? {
        guard creds.resource == nil, creds.tokenEndpoint.scheme == "https", creds.tokenEndpoint.host != nil else {
            return nil
        }
        return OAuthClient.origin(of: creds.tokenEndpoint).appendingPathComponent("mcp")
    }
}

/// What the person typed or pasted into the address field.
public enum GatewayAddress {
    /// A full address or a bare host name; `https://` is added when missing. Nil when it can't
    /// be an address (spaces, no host, another scheme).
    public static func parse(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(where: \.isWhitespace) else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard var comps = URLComponents(string: s), let scheme = comps.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = comps.host, host.contains(".") || host == "localhost"
        else { return nil }
        comps.scheme = scheme
        comps.host = host.lowercased()
        comps.fragment = nil
        return comps.url
    }

    /// The host as people read it, for messages ("Can't reach …").
    public static func host(of text: String) -> String {
        parse(text)?.host ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
