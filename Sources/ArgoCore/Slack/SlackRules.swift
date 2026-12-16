import Foundation

/// Argo's rules for turning search hits into items (requirements R1, R4, R5).
public enum SlackRules {
    public enum Query: String, Sendable, CaseIterable { case mentions, dms }

    /// Whether DMs the search flags `[BOT]` show. The DM query already asks Slack for
    /// `include_bots: false`; this decides what happens to the `[BOT]` hits that still come back
    /// (one seen was a person's reminder sent through an assistant app). `false` hides them.
    public static let includeBotFlaggedDMs = true

    /// nil when the hit must not show: the user's own message, or a bot-flagged DM when
    /// `includeBotDMs` is off.
    public static func item(from hit: SearchHit, selfId: String,
                            includeBotDMs: Bool = includeBotFlaggedDMs) -> Item? {
        if hit.authorId == selfId { return nil }
        if hit.isDM && hit.isBot && !includeBotDMs { return nil }
        let others = hit.participants.filter { $0.id != selfId }
        let kind: ItemKind
        if hit.isDM {
            kind = (others.count > 1 || !hit.channelId.hasPrefix("D")) ? .groupDM : .dm
        } else if let thread = hit.threadTs, thread != hit.ts {
            kind = .threadMention
        } else {
            kind = .channelMention
        }
        let threadTs = hit.threadTs.flatMap { $0 == hit.ts ? nil : $0 }
        return Item(channelId: hit.channelId, channelName: hit.channelName, ts: hit.ts, threadTs: threadTs,
                    kind: kind, authorId: hit.authorId, authorName: hit.authorName,
                    participants: kind == .groupDM ? others.map(\.name) : [],
                    participantIds: kind == .groupDM ? others.map(\.id) : [],
                    date: Date(timeIntervalSince1970: Double(hit.ts) ?? 0), text: hit.text,
                    permalink: hit.permalink)
    }

    /// Search arguments, per gateway.md "Queries" (including its gotchas).
    public static func searchArguments(_ query: Query, selfId: String, after: Int, limit: Int,
                                       cursor: String?) -> [String: JSONValue] {
        var args: [String: JSONValue] = [
            "natural_language_query": "",
            "after": .number(Double(after)),
            "sort": "timestamp",
            "sort_dir": "asc",
            "limit": .number(Double(limit)),
            "response_format": "detailed",
        ]
        switch query {
        case .mentions:
            // A `<@U…>` in `filters` is silently dropped; it must be a keyword.
            args["keywords"] = [.string("<@\(selfId)>")]
        case .dms:
            args["channel_types"] = "im,mpim"
            args["filters"] = .string("-from:<@\(selfId)>")
            args["include_bots"] = false   // bots came back despite the documented default
        }
        if let cursor { args["cursor"] = .string(cursor) }
        return args
    }
}
