import Foundation

/// Fetches items since a date. `SlackClient` in the app, a stub in tests.
public protocol ItemFetching: Sendable {
    func fetchItems(selfId: String, after: Int) async throws -> [Item]
}

extension SlackClient: ItemFetching {
    public func fetchItems(selfId: String, after: Int) async throws -> [Item] {
        var items: [Item] = []
        for query in SlackRules.Query.allCases {
            items += try await fetch(query, selfId: selfId, after: after).items
        }
        return items
    }
}

/// One poll step and the timing rules around it (architecture.md "Poller").
public struct Poller: Sendable {
    public static let interval: TimeInterval = 3 * 60  // user's choice, 2026-12-17
    public static let overlap: TimeInterval = 120
    public static let firstRunLookback: TimeInterval = 24 * 3600
    public static let maxBackoff: TimeInterval = 15 * 60

    public let fetcher: ItemFetching
    public init(fetcher: ItemFetching) { self.fetcher = fetcher }

    /// Both queries since `watermark − 120 s`, deduped by id. The new watermark is the newest ts seen
    /// (never moves back).
    public func poll(selfId: String, watermark: Date?, now: Date = Date()) async throws -> (items: [Item], watermark: Date) {
        let start = watermark ?? now.addingTimeInterval(-Self.firstRunLookback)
        let after = Int(start.addingTimeInterval(-Self.overlap).timeIntervalSince1970)
        var seen = Set<String>()
        let items = try await fetcher.fetchItems(selfId: selfId, after: after).filter { seen.insert($0.id).inserted }
        let newest = items.map(\.date).max()
        return (items, max(start, newest ?? start))
    }

    /// Delay before the next poll after `failures` consecutive errors (0 = healthy).
    public static func delay(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return interval }
        return min(maxBackoff, interval * pow(2, Double(min(failures, 10))))
    }
}
