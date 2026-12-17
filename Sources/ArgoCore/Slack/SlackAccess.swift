import Foundation

/// Whether a signed-in gateway gives Argo Slack.
public enum SlackAccessResult: Equatable, Sendable {
    case ready
    /// No code-mode portal tools, or no Slack server behind them, or one that stays off.
    case noSlack
    /// Slack was switched on for this login and wants its own approval in the browser.
    case needsApproval(URL)
}

/// Getting Slack switched on behind the gateway (docs/MCP gateway.md "Portal tools",
/// "Switching Slack on").
public enum SlackAccess {
    /// After sign-in: the gateway must list the code-mode portal tools (every `tools/list` page)
    /// and a Slack server that is on, or that one toggle switches on.
    public static func confirm(_ mcp: MCPClient) async throws -> SlackAccessResult {
        try await confirm(toolNames: try await mcp.listToolNames(), tools: mcp)
    }

    public static func confirm(toolNames: [String], tools: ToolCalling) async throws -> SlackAccessResult {
        guard PortalTools.offersCodeMode(toolNames) else { return .noSlack }
        return try await switchOn(tools: tools)
    }

    /// Reads the server list and toggles an off Slack server once. A link in the reply is Slack's
    /// consent page; a reply without one is checked by reading the list again, because the tool
    /// toggles rather than sets and says nothing reliable about the result.
    static func switchOn(tools: ToolCalling) async throws -> SlackAccessResult {
        let slack = PortalTools.slackServer
        switch try await PortalTools.serverState(slack, tools: tools) {
        case nil: return .noSlack
        case .enabled?: return .ready
        case .disabled?:
            if let link = try await PortalTools.toggle(slack, tools: tools) { return .needsApproval(link) }
            return try await PortalTools.serverState(slack, tools: tools) == .enabled ? .ready : .noSlack
        }
    }

    /// While Slack's approval page is open: true once the Slack server is on and the profile tool
    /// answers. Reads only; never toggles (a second toggle could switch the server off).
    public static func answers(_ reader: SlackReader) async -> Bool {
        guard case .enabled? = try? await PortalTools.serverState(PortalTools.slackServer, tools: reader.tools)
        else { return false }
        return (try? await reader.whoamiWithoutServerCheck()) != nil
    }
}
