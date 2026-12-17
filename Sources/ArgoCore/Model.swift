import Foundation

public enum ItemKind: String, Codable, Sendable { case dm, groupDM, channelMention, threadMention }

/// One Slack message, as the poller found it.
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
    public let participantIds: [String] // same order as `participants`; empty in state saved before ids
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

    /// A DM or group DM: grouped by conversation (R17).
    public var isDirect: Bool { kind == .dm || kind == .groupDM }
    /// Slack ts as a number, for ordering within a conversation.
    public var tsValue: Double { Double(ts) ?? date.timeIntervalSince1970 }
}

/// The three types the UI shows (R16): group DMs count as DM.
public enum DisplayKind: String, Sendable { case dm, channel, thread }

/// One line of the list: a whole DM conversation (1:1 or group), or one mention.
public struct DisplayRow: Identifiable, Hashable, Sendable {
    /// `dm:<channelId>` for a conversation, the message id for a mention.
    public let id: String
    public let kind: DisplayKind
    /// Messages waiting, oldest first (one for a mention). Never empty.
    public let messages: [Item]

    public init(id: String, kind: DisplayKind, messages: [Item]) {
        self.id = id
        self.kind = kind
        self.messages = messages
    }

    /// The latest waiting message: what the row shows.
    public var last: Item { messages[messages.count - 1] }
    /// How many messages wait since the user last addressed this conversation.
    public var count: Int { messages.count }
    /// The oldest waiting message's date: the row's place in the list and its waiting time.
    public var oldest: Date { messages[0].date }
    public var isGroup: Bool { last.kind == .groupDM }

    public static func id(for item: Item) -> String { item.isDirect ? "dm:\(item.channelId)" : item.id }

    /// Groups open messages into rows, oldest waiting first (R6, R17).
    public static func build(_ items: [Item]) -> [DisplayRow] {
        var groups: [String: [Item]] = [:]
        var order: [String] = []
        for item in items {
            let key = id(for: item)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        let rows = order.map { key -> DisplayRow in
            let msgs = groups[key]!.sorted { ($0.date, $0.tsValue) < ($1.date, $1.tsValue) }
            let kind: DisplayKind = switch msgs[0].kind {
            case .dm, .groupDM: .dm
            case .channelMention: .channel
            case .threadMention: .thread
            }
            return DisplayRow(id: key, kind: kind, messages: msgs)
        }
        return rows.sorted { ($0.oldest, $0.id) < ($1.oldest, $1.id) }
    }
}

public enum SourceStatus: Equatable, Sendable { case ok(lastCheck: Date), signedOut, error(String) }

@MainActor public protocol ItemSource: AnyObject {
    /// What waits: one row per DM conversation or mention, oldest waiting first.
    var rows: [DisplayRow] { get }
    var status: SourceStatus { get }
    /// Marks a whole row addressed: a DM conversation up to its latest message, or one mention.
    func markAddressed(_ rowId: DisplayRow.ID)
    /// Restores the last row marked addressed (one level).
    func undoLastAddressed()
    func signIn() async
    /// Whether the UI offers "Sign in" now (signed out, a failed sign-in, Slack waiting for approval).
    var canSignIn: Bool { get }
    /// A downloaded profile photo for a Slack user id, if one is cached on disk.
    func avatarFile(for userId: String) -> URL?
    /// Slack team id for `slack://` links (`SlackLinks`); nil opens the https permalink.
    var slackTeamId: String? { get }
    var onChange: (() -> Void)? { get set }
    /// The signed-in person's Slack name, for the menu (nil until known).
    var selfName: String? { get }
    /// Removes the login; the browser does not open by itself afterwards.
    func signOut() async
}

public extension ItemSource {
    var canSignIn: Bool { status == .signedOut }
    func avatarFile(for userId: String) -> URL? { nil }
    var slackTeamId: String? { nil }
    var selfName: String? { nil }
    func signOut() async {}
}
