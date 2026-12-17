import Foundation

/// Gateway addresses the person already uses in Claude Code, offered on setup's address step
/// (docs/Claude Code config.md). Read-only: reads Claude Code's config files and never runs
/// `claude` (which would start MCP servers). Keeps streamable HTTP servers (`http`,
/// `streamable-http`) with an https address, since the address check speaks only that
/// transport; never reads their headers or env, and skips addresses with a query or user part.
/// Missing or malformed files give no suggestions, never an error.
public enum ClaudeCodeConfig {
    /// The entry types Argo offers: Claude Code's streamable HTTP type and its alias. Not `sse`
    /// (the older SSE transport) or `stdio` (a local command).
    static let remoteTypes: Set<String> = ["http", "streamable-http"]

    /// Up to `limit` distinct addresses, from `<home>/.claude.json` (user servers, then each
    /// project's) and the `.mcp.json` of the project folders it lists. The composition root
    /// passes the real home folder; tests pass a temporary one. Blocking file reads: call off main.
    public static func suggestions(home: URL, limit: Int = 3) -> [URL] {
        guard let data = try? Data(contentsOf: home.appendingPathComponent(".claude.json")) else { return [] }
        let config = parseClaudeJSON(data)
        var found = config.servers
        for folder in config.projectFolders {
            let file = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(".mcp.json")
            if let data = try? Data(contentsOf: file) { found += parseMCPJSON(data) }
        }
        return Array(dedupe(found).prefix(limit))
    }

    /// `~/.claude.json`: the remote servers it names (top-level `mcpServers`, then each
    /// `projects.<path>.mcpServers`) and the project folders it lists. JSON parsing loses the
    /// file's order, so projects go by path and servers by name, the same from run to run.
    static func parseClaudeJSON(_ data: Data) -> (servers: [URL], projectFolders: [String]) {
        guard let root = object(data) else { return ([], []) }
        var servers = remoteServers(root["mcpServers"])
        var folders: [String] = []
        if let projects = root["projects"] as? [String: Any] {
            for path in projects.keys.sorted() {
                if path.hasPrefix("/") { folders.append(path) }
                servers += remoteServers((projects[path] as? [String: Any])?["mcpServers"])
            }
        }
        return (servers, folders)
    }

    /// A project's `.mcp.json`: the remote servers under `mcpServers`.
    static func parseMCPJSON(_ data: Data) -> [URL] {
        guard let root = object(data) else { return [] }
        return remoteServers(root["mcpServers"])
    }

    /// The https addresses of streamable HTTP entries, by server name so the order holds from
    /// run to run.
    private static func remoteServers(_ value: Any?) -> [URL] {
        guard let servers = value as? [String: Any] else { return [] }
        return servers.keys.sorted().compactMap { name in
            guard let server = servers[name] as? [String: Any],
                  let type = (server["type"] as? String)?.lowercased(), remoteTypes.contains(type),
                  let text = server["url"] as? String,
                  text.lowercased().hasPrefix("https://"),
                  // `parse` also refuses a user or password part.
                  let url = GatewayAddress.parse(text),
                  // A query may hold a key: never shown, never offered.
                  url.query == nil
            else { return nil }
            return url
        }
    }

    /// Hosts are already lowercased by `parse`; one trailing slash does not make another address.
    private static func dedupe(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { url in
            var key = url.absoluteString
            if key.hasSuffix("/") { key.removeLast() }
            return seen.insert(key).inserted
        }
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
