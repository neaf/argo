import Foundation

public enum ItemKind: String, Codable, Sendable { case dm, groupDM, channelMention, threadMention }

public struct Item: Codable, Hashable, Identifiable, Sendable {
    public var id: String { "\(channelId):\(ts)" }
    public let channelId: String        // C…, D…, G…
    public let channelName: String?     // "#backend"; nil for DMs
    public let ts: String               // Slack message ts
    public let threadTs: String?        // from permalink, if a thread reply
    public let kind: ItemKind
    public let authorId: String
    public let authorName: String
    public let participants: [String]   // group DM names
    public let date: Date
    public let text: String             // Slack markdown-ish text as received
    public let permalink: URL?

    public init(
        channelId: String, channelName: String?, ts: String, threadTs: String?, kind: ItemKind,
        authorId: String, authorName: String, participants: [String], date: Date, text: String,
        permalink: URL?
    ) {
        self.channelId = channelId
        self.channelName = channelName
        self.ts = ts
        self.threadTs = threadTs
        self.kind = kind
        self.authorId = authorId
        self.authorName = authorName
        self.participants = participants
        self.date = date
        self.text = text
        self.permalink = permalink
    }
}

public enum SourceStatus: Equatable, Sendable { case ok(lastCheck: Date), signedOut, error(String) }

@MainActor public protocol ItemSource: AnyObject {
    var items: [Item] { get }               // open (not addressed) items
    var status: SourceStatus { get }
    func markAddressed(_ id: Item.ID)
    func undoLastAddressed()
    func signIn() async
    /// Whether the UI offers "Sign in" now (signed out, a failed sign-in, Slack waiting for approval).
    var canSignIn: Bool { get }
    var onChange: (() -> Void)? { get set }
}

public extension ItemSource {
    var canSignIn: Bool { status == .signedOut }
}
