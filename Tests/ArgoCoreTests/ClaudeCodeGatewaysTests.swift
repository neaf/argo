import Foundation
import Testing
@testable import ArgoCore

/// Fictional Claude Code config: user servers, two projects, local and remote kinds.
private let claudeJSON = """
{
  "numStartups": 12,
  "mcpServers": {
    "northwind": { "type": "http", "url": "https://mcp-gateway.northwind.example/mcp",
                   "headers": { "Authorization": "Bearer fictional" } },
    "local-tool": { "type": "stdio", "command": "npx", "args": ["tool"], "env": { "KEY": "fictional" } },
    "plain": { "type": "http", "url": "http://insecure.example/mcp" },
    "no-type": { "url": "https://untyped.example/mcp" }
  },
  "projects": {
    "PROJECT_A": {
      "mcpServers": {
        "again": { "type": "http", "url": "https://MCP-GATEWAY.northwind.example/mcp" },
        "stream": { "type": "sse", "url": "https://tools.contoso.example/mcp/sse" }
      }
    },
    "PROJECT_B": { "allowedTools": [] },
    "not-a-path": { "mcpServers": { "ws": { "type": "ws", "url": "wss://ws.example/mcp" } } }
  }
}
"""

private let mcpJSON = """
{ "mcpServers": {
    "fabrikam": { "type": "streamable-http", "url": "https://mcp.fabrikam.example/mcp" },
    "keyed": { "type": "http", "url": "https://keyed.example/mcp?api_key=fictional" },
    "northwind": { "type": "http", "url": "https://mcp-gateway.northwind.example/mcp/" }
} }
"""

@Suite struct ClaudeCodeGatewaysTests {
    private func home() throws -> (home: URL, a: URL, b: URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("argo-claude-\(UUID().uuidString)")
        let a = home.appendingPathComponent("work/a"), b = home.appendingPathComponent("work/b")
        for dir in [a, b] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let json = claudeJSON.replacingOccurrences(of: "PROJECT_A", with: a.path)
            .replacingOccurrences(of: "PROJECT_B", with: b.path)
        try Data(json.utf8).write(to: home.appendingPathComponent(".claude.json"))
        return (home, a, b)
    }

    @Test func keepsOnlyRemoteHTTPSServers() {
        let parsed = ClaudeCodeGateways.parseClaudeJSON(Data(claudeJSON.utf8))
        #expect(parsed.servers.map(\.absoluteString) == [
            "https://mcp-gateway.northwind.example/mcp",
            "https://mcp-gateway.northwind.example/mcp",
            "https://tools.contoso.example/mcp/sse",
        ])
        #expect(parsed.projectFolders.isEmpty)  // the placeholders are not absolute paths
    }

    @Test func readsProjectFilesAndDedupes() throws {
        let (home, _, b) = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(mcpJSON.utf8).write(to: b.appendingPathComponent(".mcp.json"))
        #expect(ClaudeCodeGateways.find(home: home).map(\.absoluteString) == [
            "https://mcp-gateway.northwind.example/mcp",
            "https://tools.contoso.example/mcp/sse",
            "https://mcp.fabrikam.example/mcp",
        ])
        #expect(ClaudeCodeGateways.find(home: home, limit: 1).count == 1)
    }

    @Test func missingOrBrokenFilesFindNothing() throws {
        let (home, a, _) = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("{ not json".utf8).write(to: a.appendingPathComponent(".mcp.json"))
        #expect(ClaudeCodeGateways.find(home: home).count == 2)
        #expect(ClaudeCodeGateways.find(home: home.appendingPathComponent("nobody")).isEmpty)
        #expect(ClaudeCodeGateways.parseClaudeJSON(Data("[1, 2]".utf8)).servers.isEmpty)
        #expect(ClaudeCodeGateways.parseMCPJSON(Data(#"{"mcpServers": ["x"]}"#.utf8)).isEmpty)
    }

    @MainActor @Test func foundAddressFillsTheFieldAndChecks() async throws {
        let found = [URL(string: "https://mcp-gateway.northwind.example/mcp")!]
        let checked = SetupFlowTests.Log()
        let backend = SetupBackend(
            check: { checked.add($0.absoluteString); return .unreachable },
            signIn: { _, _ in }, confirmSlack: { _ in .noSlack }, slackAnswers: { _ in false },
            whoami: { _ in "" }, openURL: { _ in }, suggestions: { found })
        let flow = SetupFlow(backend: backend, connections: ConnectionStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("argo-test-\(UUID().uuidString)/connection.json")))
        for _ in 0..<100 where flow.snapshot.found.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(flow.snapshot.suggestions == found)
        flow.use(found[0])
        #expect(flow.snapshot.address == found[0].absoluteString)
        #expect(flow.snapshot.suggestions.isEmpty)  // the one in the field is not offered again
        for _ in 0..<100 where flow.snapshot.stage != .connect || flow.snapshot.problem == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(checked.all == [found[0].absoluteString])
        #expect(flow.snapshot.problem == .unreachable(host: "mcp-gateway.northwind.example"))
    }
}
