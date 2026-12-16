import Foundation

/// Persistent state: open items, addressed ids (so a re-fetch never resurrects them), watermark.
public struct ArgoState: Codable, Sendable, Equatable {
    public var openItems: [Item] = []
    /// Addressed item id → message date, kept so overlapping fetches skip them.
    public var addressed: [String: Date] = [:]
    public var watermark: Date?
    public var selfId: String?
    public var selfName: String?

    public init() {}

    /// Adds fetched items that are neither open nor addressed. Returns the ones added.
    @discardableResult
    public mutating func merge(_ fetched: [Item]) -> [Item] {
        var known = Set(openItems.map(\.id)).union(addressed.keys)
        var added: [Item] = []
        for item in fetched where !known.contains(item.id) {
            known.insert(item.id)
            added.append(item)
        }
        openItems += added
        openItems.sort { $0.date < $1.date }
        return added
    }

    public mutating func markAddressed(_ id: Item.ID) -> Item? {
        guard let index = openItems.firstIndex(where: { $0.id == id }) else { return nil }
        let item = openItems.remove(at: index)
        addressed[id] = item.date
        return item
    }

    public mutating func restore(_ item: Item) {
        addressed[item.id] = nil
        if !openItems.contains(where: { $0.id == item.id }) {
            openItems.append(item)
            openItems.sort { $0.date < $1.date }
        }
    }

    /// Forgets addressed ids far older than anything a fetch could return again.
    public mutating func pruneAddressed(keep: TimeInterval = 7 * 86400) {
        guard let watermark else { return }
        let cutoff = watermark.addingTimeInterval(-keep)
        addressed = addressed.filter { $0.value >= cutoff }
    }
}

/// JSON file in `~/Library/Application Support/Argo/state.json`.
public struct Store: Sendable {
    public let url: URL

    public init(url: URL = Store.defaultURL) { self.url = url }

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Argo/state.json")
    }

    public func load() -> ArgoState {
        guard let data = try? Data(contentsOf: url) else { return ArgoState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode(ArgoState.self, from: data)) ?? ArgoState()
    }

    public func save(_ state: ArgoState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: url, options: .atomic)
    }
}
