import Foundation

public enum ItemKind: String, Codable, Sendable { case dm, groupDM, channelMention, threadMention }

/// One Slack message, as a Slack read found it. Its text stays as captured: an edit or a deletion
/// in Slack later does not change a message already in the list.
public struct Item: Codable, Hashable, Identifiable, Sendable {
    public var id: String { "\(channelId):\(ts)" }
    public let channelId: String        // C…, D…, G…
    public let channelName: String?     // "#backend"; nil for DMs
    public let ts: String               // Slack message ts
    public let threadTs: String?        // from permalink, if a thread reply
    public let kind: ItemKind
    public let authorId: String
    public let authorName: String
    public let participants: [String]   // group DM names (without the user)
    public let participantIds: [String] // same order as `participants`
    public let date: Date
    public let text: String             // Slack markdown-ish text as received
    public let permalink: URL?

    public init(
        channelId: String, channelName: String?, ts: String, threadTs: String?, kind: ItemKind,
        authorId: String, authorName: String, participants: [String], participantIds: [String] = [],
        date: Date, text: String, permalink: URL?
    ) {
        self.channelId = channelId
        self.channelName = channelName
        self.ts = ts
        self.threadTs = threadTs
        self.kind = kind
        self.authorId = authorId
        self.authorName = authorName
        self.participants = participants
        self.participantIds = participantIds
        self.date = date
        self.text = text
        self.permalink = permalink
    }

    enum CodingKeys: String, CodingKey {
        case channelId, channelName, ts, threadTs, kind, authorId, authorName, participants, participantIds, date,
             text, permalink
    }

    /// A version 2 state file written before group DMs kept their members' ids has items without
    /// `participantIds` (docs/Data files.md "State"); both arrays default to empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        channelId = try c.decode(String.self, forKey: .channelId)
        channelName = try c.decodeIfPresent(String.self, forKey: .channelName)
        ts = try c.decode(String.self, forKey: .ts)
        threadTs = try c.decodeIfPresent(String.self, forKey: .threadTs)
        kind = try c.decode(ItemKind.self, forKey: .kind)
        authorId = try c.decode(String.self, forKey: .authorId)
        authorName = try c.decode(String.self, forKey: .authorName)
        participants = try c.decodeIfPresent([String].self, forKey: .participants) ?? []
        participantIds = try c.decodeIfPresent([String].self, forKey: .participantIds) ?? []
        date = try c.decode(Date.self, forKey: .date)
        text = try c.decode(String.self, forKey: .text)
        permalink = try c.decodeIfPresent(URL.self, forKey: .permalink)
    }

    /// A DM or group DM: grouped by conversation.
    public var isDirect: Bool { kind == .dm || kind == .groupDM }
    /// Slack ts as a number, for ordering within a conversation.
    public var tsValue: Double { Double(ts) ?? date.timeIntervalSince1970 }

    /// Oldest first; two messages in the same second go by ts, as `DisplayRow.build` orders them.
    static func listOrder(_ a: Item, _ b: Item) -> Bool { (a.date, a.tsValue) < (b.date, b.tsValue) }
}
