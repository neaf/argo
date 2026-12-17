import Foundation

/// Wires OAuth, MCP and Slack together for one company MCP gateway. The address comes from the
/// person's setup (`ConnectionStore`); the code holds none.
public struct Gateway: Sendable {
    public let endpoint: URL
    public let auth: OAuthClient
    public let mcp: MCPClient
    public let slack: SlackClient
    private let store: CredentialStore

    /// Whether a login is stored (does not check that it still works).
    public var hasCredentials: Bool { ((try? store.load()) ?? nil) != nil }

    public init(endpoint: URL,
                store: CredentialStore = KeychainCredentialStore(),
                transport: HTTPTransport = URLSessionTransport()) {
        self.endpoint = endpoint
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

// MARK: Setup checks

/// What an address answered before sign-in.
public enum AddressCheck: Equatable, Sendable {
    /// An MCP server that asks for an OAuth sign-in Argo can do; the URL is the MCP endpoint.
    case ok(URL)
    /// No answer: a typo, no network, or the host is down.
    case unreachable
    /// The host answered, but not as an MCP server with a sign-in Argo can use.
    case notMCP
}

/// Whether a signed-in gateway gives Argo Slack.
public enum SlackAccess: Equatable, Sendable {
    case ready
    /// No code-mode portal tools, or no Slack server behind them.
    case noSlack
    /// Slack was switched on for this login and wants its own approval in the browser.
    case needsApproval(URL)
}

extension Gateway {
    /// Checks an address before any sign-in: it must answer an unauthenticated MCP request with
    /// 401 and a Bearer challenge, publish OAuth metadata (protected resource → authorization
    /// server) and allow client registration. A bare host also tries `/mcp`, the usual path.
    public static func check(_ address: URL, transport: HTTPTransport = URLSessionTransport()) async -> AddressCheck {
        var candidates = [address]
        if address.path.isEmpty || address.path == "/" {
            candidates.append(OAuthClient.origin(of: address).appendingPathComponent("mcp"))
        }
        var answered = false
        for url in candidates {
            switch await probe(url, transport: transport) {
            case .ok(let endpoint): return .ok(endpoint)
            case .notMCP: answered = true
            case .unreachable: break
            }
        }
        return answered ? .notMCP : .unreachable
    }

    static func probe(_ url: URL, transport: HTTPTransport) async -> AddressCheck {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": MCPClient.protocolVersion, "capabilities": [String: Any](),
                       "clientInfo": ["name": "argo", "version": "0.1"]],
        ])
        guard let (_, response) = try? await transport.send(request) else { return .unreachable }
        let challenge = response.value(forHTTPHeaderField: "WWW-Authenticate") ?? ""
        guard response.statusCode == 401, challenge.lowercased().hasPrefix("bearer") else { return .notMCP }
        let auth = OAuthClient(resource: url, transport: transport, store: MemoryCredentialStore())
        guard let meta = await auth.publishedMetadata(), meta.registrationEndpoint != nil else { return .notMCP }
        return .ok(url)
    }

    /// After sign-in: the gateway must list the code-mode portal tools and a Slack server. A Slack
    /// server that is off is switched on, as the poller does; Slack may then ask for approval.
    public func confirmSlack() async throws -> SlackAccess {
        let tools = try await mcp.listToolNames()
        guard tools.contains(SlackClient.executeTool), tools.contains(Self.listServersTool) else { return .noSlack }
        switch try await slackServerState() {
        case nil: return .noSlack
        case .enabled?: return .ready
        case .disabled?:
            do {
                try await slack.ensureSlackServerEnabled()
                return .ready
            } catch GatewayError.slackAuthorization(let url) {
                return .needsApproval(url)
            }
        }
    }

    /// While Slack's approval page is open: true once the Slack server is on and answers.
    /// Never switches the server again (a second toggle could turn it off).
    public func slackAnswers() async -> Bool {
        guard case .enabled? = try? await slackServerState() else { return false }
        return (try? await slack.whoami()) != nil
    }

    static let listServersTool = "portal_list_servers"

    private func slackServerState() async throws -> SlackClient.ServerState? {
        let list = try await mcp.callTool(Self.listServersTool, arguments: [:])
        return SlackClient.serverState(SlackClient.slackServerId, in: list)
    }
}
