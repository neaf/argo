// Stand-in copy of the contract from .ai-notes/argo/architecture.md, for UI work only.
// The core branch owns this file; drop this copy at merge.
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
}

public enum SourceStatus: Equatable, Sendable { case ok(lastCheck: Date), signedOut, error(String) }

@MainActor public protocol ItemSource: AnyObject {
    var items: [Item] { get }               // open (not addressed) items
    var status: SourceStatus { get }
    func markAddressed(_ id: Item.ID)
    func undoLastAddressed()
    func signIn() async
    var onChange: (() -> Void)? { get set }
}
