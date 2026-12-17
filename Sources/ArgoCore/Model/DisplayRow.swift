import Foundation

/// The three types the UI shows: group DMs count as DM.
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

    /// Groups open messages into rows: DMs per conversation, mentions per message, oldest
    /// waiting first.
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
