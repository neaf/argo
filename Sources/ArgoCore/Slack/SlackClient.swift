import Foundation

/// Something that runs a gateway tool and returns its text. `MCPClient` in the app, a stub in tests.
public protocol ToolCalling: Sendable {
    func callTool(_ name: String, arguments: [String: JSONValue]) async throws -> String
}

extension MCPClient: ToolCalling {}

/// Reads one query since a date. `SlackClient` in the app, a stub in tests.
public protocol ItemFetching: Sendable {
    func fetch(_ query: SlackQuery, selfId: String, after: Int) async throws -> QueryRead
}

extension SlackClient: ItemFetching {}

/// Read-only Slack access through `portal_codemode_execute`.
public actor SlackClient {
    public static let executeTool = "portal_codemode_execute"
    public static let maxPages = 10
    public static let pageLimit = 20     // search maximum

    private let tools: ToolCalling
    private var limit = SlackClient.pageLimit
    private var serverChecked = false

    public init(tools: ToolCalling) { self.tools = tools }

    /// Runs one read/search Slack tool. The script is checked against the whitelist before sending.
    public func run(_ tool: String, _ arguments: [String: JSONValue]) async throws -> String {
        let js = try CodeMode.script(tool: tool, arguments: arguments)
        if !serverChecked {
            try await ensureSlackServerEnabled()
            serverChecked = true
        }
        return try await tools.callTool(Self.executeTool, arguments: ["code": .string(js)])
    }

    /// Profile photo URLs for up to four user ids in one execute (docs/Slack through the gateway.md "Profile photos").
    /// A missing key means that lookup failed and should be retried; `.none` means no photo.
    public func avatarURLs(for ids: [String]) async throws -> [String: URL?] {
        let args = ids.map(AvatarLookup.arguments)
        let js = try CodeMode.batchScript(tool: AvatarLookup.tool, argumentsList: args)
        if !serverChecked {
            try await ensureSlackServerEnabled()
            serverChecked = true
        }
        let text = try await tools.callTool(Self.executeTool, arguments: ["code": .string(js)])
        return try AvatarLookup.parse(text, ids: ids)
    }

    public func whoami() async throws -> (id: String, name: String) {
        try SlackParser.parseProfile(try await run("slack_read_user_profile", ["response_format": "detailed"]))
    }

    /// The pages of one query since `after` (unix seconds, inclusive), up to `maxPages`.
    /// `complete` is false when the cap stopped it with a next page still offered.
    public func fetch(_ query: SlackQuery, selfId: String, after: Int) async throws -> QueryRead {
        var cursor: String?
        var items: [Item] = []
        var newest: Double?
        var hits = 0
        var pages = 0
        repeat {
            let page = try await searchPage(query, selfId: selfId, after: after, cursor: cursor)
            pages += 1
            hits += page.hits.count
            // Own messages count too: the search read past them, sorted by time.
            for ts in page.hits.compactMap({ Double($0.ts) }) { newest = max(newest ?? ts, ts) }
            items += page.hits.compactMap { SlackRules.item(from: $0, selfId: selfId) }
            cursor = page.nextCursor
        } while cursor != nil && pages < Self.maxPages
        return QueryRead(items: items, complete: cursor == nil, newest: newest.map(Date.init(timeIntervalSince1970:)),
                         hits: hits, pages: pages)
    }

    /// The gateway cuts execute results at about 8k tokens; on a cut, halve the page size and retry.
    private func searchPage(_ query: SlackQuery, selfId: String, after: Int, cursor: String?) async throws -> SearchPage {
        while true {
            let args = SlackRules.searchArguments(query, selfId: selfId, after: after, limit: limit, cursor: cursor)
            do {
                return try SlackParser.parseSearch(try await run("slack_search_public_and_private", args))
            } catch SlackFormatError.truncated where limit > 2 {
                limit = max(2, limit / 2)
            }
        }
    }

    public static let slackServerId = "slack-mcp"

    /// Turns the gateway's Slack server on for this client if it is off (a fresh login may start
    /// with it off). The toggle may answer with a sign-in link for Slack itself.
    public func ensureSlackServerEnabled() async throws {
        let list = try await tools.callTool("portal_list_servers", arguments: [:])
        switch Self.serverState(Self.slackServerId, in: list) {
        case .enabled?: return
        case nil: throw GatewayError.tool("the gateway lists no \(Self.slackServerId) server")
        case .disabled?:
            let reply = try await tools.callTool("portal_toggle_single_server",
                                                 arguments: ["server_id": .string(Self.slackServerId), "action": "toggle"])
            if let url = reply.firstMatch(of: #/https://[^\s)"'\]]+/#).map({ String($0.0) }), let link = URL(string: url) {
                throw GatewayError.slackAuthorization(link)
            }
        }
    }

    enum ServerState { case enabled, disabled }

    /// Reads `- Slack MCP (slack-mcp): ✓ enabled` lines from `portal_list_servers`.
    static func serverState(_ id: String, in list: String) -> ServerState? {
        for line in list.split(separator: "\n") where line.contains("(\(id)):") {
            return line.contains("✓") || line.lowercased().hasSuffix(" enabled") ? .enabled : .disabled
        }
        return nil
    }
}
