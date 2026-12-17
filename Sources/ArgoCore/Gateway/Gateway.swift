import Foundation

/// Wires OAuth and MCP together for one MCP gateway endpoint. The address comes from the
/// person's setup (`ConnectionFile`); the code holds none. The login store is always passed in:
/// the composition roots own the one `LoginVault`, and tests pass a memory one. Slack reads go
/// through a `SlackReader` over `mcp`.
public struct Gateway: Sendable {
    public let endpoint: URL
    public let vault: LoginVault
    public let auth: OAuthClient
    public let mcp: MCPClient

    public init(endpoint: URL, vault: LoginVault, transport: HTTPTransport = URLSessionTransport()) {
        self.endpoint = endpoint
        self.vault = vault
        auth = OAuthClient(resource: endpoint, transport: transport, vault: vault)
        mcp = MCPClient(endpoint: endpoint, auth: auth, transport: transport)
    }

    /// Opens a URL in the default browser without AppKit.
    public static func openInBrowser(_ url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [url.absoluteString]
        try? process.run()
    }
}
