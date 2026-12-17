import Foundation

/// The code-mode portal's own tools: their names, the server list they answer and the one
/// toggle (docs/MCP gateway.md "Portal tools", "Switching Slack on"). Only this file knows the
/// server list's text.
public enum PortalTools {
    /// Runs a short JavaScript function against the upstream servers; every Slack read.
    public static let execute = "portal_codemode_execute"
    /// Lists upstream tools; used by hand through `argo-probe tools`.
    public static let search = "portal_codemode_search"
    public static let listServers = "portal_list_servers"
    public static let toggleServer = "portal_toggle_single_server"
    /// Slack's server behind the portal.
    public static let slackServer = "slack-mcp"

    /// Whether a `tools/list` answer (all pages) holds the two tools Argo needs.
    public static func offersCodeMode(_ toolNames: [String]) -> Bool {
        toolNames.contains(execute) && toolNames.contains(listServers)
    }

    public enum ServerState: Equatable, Sendable { case enabled, disabled }

    /// A server's state in `portal_list_servers` text: lines like `- Slack MCP (slack-mcp): ✓ enabled`.
    /// Nil when no line names the server.
    public static func serverState(_ id: String, in list: String) -> ServerState? {
        for line in list.split(separator: "\n") where line.contains("(\(id)):") {
            return line.contains("✓") || line.lowercased().hasSuffix(" enabled") ? .enabled : .disabled
        }
        return nil
    }

    /// Reads the server list and returns `id`'s state.
    public static func serverState(_ id: String, tools: ToolCalling) async throws -> ServerState? {
        serverState(id, in: try await tools.callTool(listServers, arguments: [:]))
    }

    /// Toggles `id` once and returns the consent link in the reply, if any. The tool toggles
    /// rather than sets, so callers call it only for a server they just read as off.
    public static func toggle(_ id: String, tools: ToolCalling) async throws -> URL? {
        consentLink(in: try await tools.callTool(toggleServer, arguments: ["server_id": .string(id), "action": "toggle"]))
    }

    /// The first `https://…` in a toggle reply: the upstream server's own consent page.
    static func consentLink(in reply: String) -> URL? {
        reply.firstMatch(of: #/https://[^\s)"'\]]+/#).flatMap { URL(string: String($0.0)) }
    }
}
