import Foundation

/// Reads one query since a date. `SlackReader` in the app, a stub in tests.
public protocol ItemFetching: Sendable {
    func read(_ query: SlackQuery, selfId: String, after: Int) async throws -> QueryRead
}

extension SlackReader: ItemFetching {}

/// Read-only Slack access through `portal_codemode_execute` (docs/Slack through the gateway.md).
/// Before its first Slack call the reader makes sure the gateway's Slack server is on; that
/// check runs once per reader, shared by calls that arrive while it runs.
public actor SlackReader {
    public static let maxPages = 10
    /// The search maximum; every `read` starts here.
    public static let pageLimit = 20
    public static let minPageLimit = 2

    static let profileTool = "slack_read_user_profile"
    static let searchTool = "slack_search_public_and_private"

    public nonisolated let tools: ToolCalling
    private var serverReady = false
    private var serverCheck: Task<Void, Error>?

    public init(tools: ToolCalling) { self.tools = tools }

    /// Runs one read/search Slack tool and returns the raw execute text (`argo-probe read`).
    /// The script is checked against the read-only rules before sending.
    public func run(_ tool: String, _ arguments: [String: JSONValue]) async throws -> String {
        let js = try CodeMode.script(tool: tool, arguments: arguments)
        try await ensureSlackServer()
        return try await execute(js)
    }

    public func whoami() async throws -> (id: String, name: String) {
        try SlackParser.parseProfile(try await run(Self.profileTool, ["response_format": "detailed"]))
    }

    /// The profile call without the server check: `SlackAccess.answers` reads the server list itself
    /// and must never switch the server.
    func whoamiWithoutServerCheck() async throws -> (id: String, name: String) {
        let js = try CodeMode.script(tool: Self.profileTool, arguments: ["response_format": "detailed"])
        return try SlackParser.parseProfile(try await execute(js))
    }

    /// The pages of one query since `after` (unix seconds, inclusive), up to `maxPages`.
    /// `complete` is false when the cap stopped it with a next page still offered.
    public func read(_ query: SlackQuery, selfId: String, after: Int) async throws -> QueryRead {
        var limit = Self.pageLimit
        var cursor: String?
        var items: [Item] = []
        var newest: Double?
        var hits = 0
        var pages = 0
        repeat {
            let page = try await searchPage(query, selfId: selfId, after: after, cursor: cursor, limit: &limit)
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

    /// On a cut result the page size halves for the rest of this `read` only
    /// (docs/MCP gateway.md "Truncated execute results").
    private func searchPage(_ query: SlackQuery, selfId: String, after: Int, cursor: String?,
                            limit: inout Int) async throws -> SearchPage {
        while true {
            let args = SlackRules.searchArguments(query, selfId: selfId, after: after, limit: limit, cursor: cursor)
            do {
                return try SlackParser.parseSearch(try await run(Self.searchTool, args))
            } catch SlackFormatError.truncated where limit > Self.minPageLimit {
                limit = max(Self.minPageLimit, limit / 2)
            }
        }
    }

    /// Profile photos for up to four user ids in one execute
    /// (docs/Slack through the gateway.md "Profile photos"). Every id gets a result.
    public func avatars(_ ids: [String]) async throws -> [String: AvatarLookup.Result] {
        if ids.isEmpty { return [:] }
        let js = try CodeMode.batchScript(tool: AvatarLookup.tool, argumentsList: ids.map(AvatarLookup.arguments))
        try await ensureSlackServer()
        return try AvatarLookup.parse(try await execute(js), ids: ids)
    }

    private func execute(_ js: String) async throws -> String {
        try await tools.callTool(PortalTools.execute, arguments: ["code": .string(js)])
    }

    /// The one Slack server check of this reader. A failed check runs again on the next call.
    private func ensureSlackServer() async throws {
        if serverReady { return }
        let task: Task<Void, Error>
        if let running = serverCheck {
            task = running
        } else {
            let tools = self.tools
            task = Task {
                switch try await SlackAccess.switchOn(tools: tools) {
                case .ready: return
                case .noSlack: throw SlackError.noSlackServer
                case .needsApproval(let link): throw SlackError.slackAuthorization(link)
                }
            }
            serverCheck = task
        }
        do {
            try await task.value
            serverReady = true
        } catch {
            if serverCheck == task { serverCheck = nil }
            throw error
        }
    }
}

/// Errors of Argo's Slack reads, apart from the result format (`SlackFormatError`).
public enum SlackError: Error, Equatable, Sendable, CustomStringConvertible {
    /// A script failed the read-only rules and was not sent.
    case forbiddenCode(String)
    /// The gateway switched Slack on and Slack wants its own approval in the browser.
    case slackAuthorization(URL)
    /// The gateway lists no Slack server, or it is still off after the one toggle.
    case noSlackServer

    public var description: String {
        switch self {
        case .forbiddenCode(let msg): "refused code-mode script: \(msg)"
        case .slackAuthorization(let url): "Slack needs a sign-in in the browser: \(url.host ?? "")"
        case .noSlackServer: "the gateway's \(PortalTools.slackServer) server is missing or off"
        }
    }
}
