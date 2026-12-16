import Foundation

/// Wires OAuth, MCP and Slack together for the company gateway.
public struct Gateway: Sendable {
    public static let defaultEndpoint = URL(string: "https://mcp-gateway.example.com/mcp")!

    public let auth: OAuthClient
    public let mcp: MCPClient
    public let slack: SlackClient
    private let store: CredentialStore

    /// Whether a login is stored (does not check that it still works).
    public var hasCredentials: Bool { ((try? store.load()) ?? nil) != nil }

    public init(endpoint: URL = Gateway.defaultEndpoint,
                store: CredentialStore = KeychainCredentialStore(),
                transport: HTTPTransport = URLSessionTransport()) {
        self.store = store
        auth = OAuthClient(resource: endpoint, transport: transport, store: store)
        mcp = MCPClient(endpoint: endpoint, auth: auth, transport: transport)
        slack = SlackClient(tools: mcp)
    }

    /// Opens a URL in the default browser without AppKit.
    public static func openInBrowser(_ url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [url.absoluteString]
        try? process.run()
    }
}
