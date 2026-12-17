import Foundation

/// The two Slack searches Argo runs each poll. Each keeps its own watermark (`PollPlan`).
public enum SlackQuery: String, Codable, CaseIterable, Sendable { case mentions, dms }

/// Who a saved list belongs to: the gateway endpoint and the Slack user signed in through it.
/// The user id is nil until the first whoami of a new list.
public struct ConnectionOwner: Codable, Equatable, Sendable {
    public var endpoint: URL
    public var userId: String?

    public init(endpoint: URL, userId: String? = nil) {
        self.endpoint = endpoint
        self.userId = userId
    }

    /// Whether a list saved for `self` may be shown for `other`: same endpoint, and the same user
    /// when both know theirs.
    public func accepts(_ other: ConnectionOwner) -> Bool {
        guard endpoint.absoluteString == other.endpoint.absoluteString else { return false }
        guard let mine = userId, let theirs = other.userId else { return true }
        return mine == theirs
    }
}

/// What one query read in one poll.
public struct QueryRead: Equatable, Sendable {
    public var items: [Item]
    /// The query read every hit: the search answered without a next page.
    public var complete: Bool
    /// The newest hit read, own messages included; nil when the search found nothing.
    public var newest: Date?
    public var hits: Int
    public var pages: Int

    public init(items: [Item], complete: Bool, newest: Date?, hits: Int, pages: Int) {
        self.items = items
        self.complete = complete
        self.newest = newest
        self.hits = hits
        self.pages = pages
    }
}
