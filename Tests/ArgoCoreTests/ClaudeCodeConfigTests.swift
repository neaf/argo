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
        "stream": { "type": "sse", "url": "https://events.contoso.example/mcp/sse" },
        "tools": { "type": "http", "url": "https://tools.contoso.example/mcp" }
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
    "login": { "type": "http", "url": "https://someone:fictional@login.example/mcp" },
    "northwind": { "type": "http", "url": "https://mcp-gateway.northwind.example/mcp/" },
    "old": { "type": "SSE", "url": "https://old.fabrikam.example/sse" }
} }
"""

@Suite struct ClaudeCodeConfigTests {
    private func home() throws -> (dir: TempDir, a: URL, b: URL) {
        let dir = TempDir("argo-claude")
        let a = dir.file("work/a"), b = dir.file("work/b")
        for folder in [a, b] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let json = claudeJSON.replacingOccurrences(of: "PROJECT_A", with: a.path)
            .replacingOccurrences(of: "PROJECT_B", with: b.path)
        try Data(json.utf8).write(to: dir.file(".claude.json"))
        return (dir, a, b)
    }

    @Test func keepsOnlyRemoteHTTPSServers() {
        let parsed = ClaudeCodeConfig.parseClaudeJSON(Data(claudeJSON.utf8))
        #expect(parsed.servers.map(\.absoluteString) == [
            "https://mcp-gateway.northwind.example/mcp",
            "https://mcp-gateway.northwind.example/mcp",
            "https://tools.contoso.example/mcp",
        ])
        #expect(parsed.projectFolders.isEmpty)  // the placeholders are not absolute paths
    }

    /// The address check speaks streamable HTTP only, so `sse` entries are never offered.
    @Test func sseEntriesAreNotSuggested() {
        #expect(ClaudeCodeConfig.parseMCPJSON(Data(#"{"mcpServers": {"s": {"type": "sse", "url": "https://sse.example/mcp"}}}"#.utf8)).isEmpty)
        #expect(!ClaudeCodeConfig.parseMCPJSON(Data(mcpJSON.utf8)).contains { $0.host == "old.fabrikam.example" })
        #expect(!ClaudeCodeConfig.parseClaudeJSON(Data(claudeJSON.utf8)).servers.contains { $0.host == "events.contoso.example" })
    }

    @Test func readsProjectFilesAndDedupes() throws {
        let (dir, _, b) = try home()
        defer { dir.remove() }
        try Data(mcpJSON.utf8).write(to: b.appendingPathComponent(".mcp.json"))
        #expect(ClaudeCodeConfig.suggestions(home: dir.url).map(\.absoluteString) == [
            "https://mcp-gateway.northwind.example/mcp",
            "https://tools.contoso.example/mcp",
            "https://mcp.fabrikam.example/mcp",
        ])
        #expect(ClaudeCodeConfig.suggestions(home: dir.url, limit: 1).count == 1)
    }

    @Test func missingOrBrokenFilesFindNothing() throws {
        let (dir, a, _) = try home()
        defer { dir.remove() }
        try Data("{ not json".utf8).write(to: a.appendingPathComponent(".mcp.json"))
        #expect(ClaudeCodeConfig.suggestions(home: dir.url).count == 2)
        #expect(ClaudeCodeConfig.suggestions(home: dir.file("nobody")).isEmpty)
        #expect(ClaudeCodeConfig.parseClaudeJSON(Data("[1, 2]".utf8)).servers.isEmpty)
        #expect(ClaudeCodeConfig.parseMCPJSON(Data(#"{"mcpServers": ["x"]}"#.utf8)).isEmpty)
    }

    @MainActor @Test func foundAddressFillsTheFieldAndChecks() async throws {
        let found = [URL(string: "https://mcp-gateway.northwind.example/mcp")!]
        let checked = SetupFlowTests.Log()
        let dir = TempDir()
        defer { dir.remove() }
        let backend = SetupBackend(
            check: { checked.add($0.absoluteString); return .unreachable },
            signIn: { _, _ in }, confirmSlack: { _ in .noSlack }, slackAnswers: { _ in false },
            whoami: { _ in "" }, openURL: { _ in }, suggestions: { found })
        let flow = SetupFlow(backend: backend, connections: ConnectionFile(url: dir.file("connection.json")))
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
