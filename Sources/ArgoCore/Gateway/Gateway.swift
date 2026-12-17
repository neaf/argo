import Foundation

/// Wires OAuth, MCP and Slack together for one MCP gateway endpoint. The address comes from the
/// person's setup (`ConnectionFile`); the code holds none. The login store is always passed in:
/// the composition roots own the one `LoginVault`, and tests pass a memory one.
public struct Gateway: Sendable {
    public let endpoint: URL
    public let vault: LoginVault
    public let auth: OAuthClient
    public let mcp: MCPClient
    public let slack: SlackClient

    public init(endpoint: URL, vault: LoginVault, transport: HTTPTransport = URLSessionTransport()) {
        self.endpoint = endpoint
        self.vault = vault
        auth = OAuthClient(resource: endpoint, transport: transport, vault: vault)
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

// MARK: Slack after sign-in

/// Whether a signed-in gateway gives Argo Slack.
public enum SlackAccessResult: Equatable, Sendable {
    case ready
    /// No code-mode portal tools, or no Slack server behind them.
    case noSlack
    /// Slack was switched on for this login and wants its own approval in the browser.
    case needsApproval(URL)
}

extension Gateway {
    /// After sign-in: the gateway must list the code-mode portal tools (every `tools/list` page)
    /// and a Slack server. A Slack server that is off is toggled on once; Slack may then ask for
    /// approval (docs/MCP gateway.md "Switching Slack on").
    public func confirmSlack() async throws -> SlackAccessResult {
        guard PortalTools.offersCodeMode(try await mcp.listToolNames()) else { return .noSlack }
        switch try await PortalTools.serverState(PortalTools.slackServer, tools: mcp) {
        case nil: return .noSlack
        case .enabled?: return .ready
        case .disabled?:
            if let link = try await PortalTools.toggle(PortalTools.slackServer, tools: mcp) { return .needsApproval(link) }
            return .ready
        }
    }

    /// While Slack's approval page is open: true once the Slack server is on and answers.
    /// Never switches the server again (a second toggle could turn it off).
    public func slackAnswers() async -> Bool {
        guard case .enabled? = try? await PortalTools.serverState(PortalTools.slackServer, tools: mcp) else { return false }
        return (try? await slack.whoami()) != nil
    }
}
