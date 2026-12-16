import Foundation

/// What one "mark addressed" changed, so undo can put it back.
public struct AddressedAction: Sendable, Equatable {
    public let rowId: DisplayRow.ID
    /// The messages the row held.
    public let items: [Item]
    /// The DM conversation whose addressed point moved; nil for a mention.
    public let channelId: String?
    /// The conversation's addressed point before the action.
    public let previousPoint: String?
}

/// Persistent state: open messages, what was addressed (so a re-fetch never resurrects it), watermark.
///
/// Mentions are addressed one message at a time (`addressed`). A DM conversation is addressed up to
/// a message ts (`dmAddressedUpTo`): only a later message brings it back.
public struct ArgoState: Codable, Sendable, Equatable {
    public static let currentVersion = 2

    public var version = ArgoState.currentVersion
    /// Messages waiting (DM and mention alike).
    public var openItems: [Item] = []
    /// Addressed message id → message date, kept so overlapping fetches skip them.
    public var addressed: [String: Date] = [:]
    /// DM channel id → ts of the latest message the user addressed in it.
    public var dmAddressedUpTo: [String: String] = [:]
    public var watermark: Date?
    public var selfId: String?
    public var selfName: String?
    /// Slack team id (T…) from the Slack desktop app, for `slack://` links.
    public var teamId: String?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case version, openItems, addressed, dmAddressedUpTo, watermark, selfId, selfName, teamId
    }

    /// Reads version 2, and the first format (no `version`: per-message addressed ids for DMs too).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try c.decodeIfPresent(Int.self, forKey: .version)
        openItems = try c.decodeIfPresent([Item].self, forKey: .openItems) ?? []
        addressed = try c.decodeIfPresent([String: Date].self, forKey: .addressed) ?? [:]
        dmAddressedUpTo = try c.decodeIfPresent([String: String].self, forKey: .dmAddressedUpTo) ?? [:]
        watermark = try c.decodeIfPresent(Date.self, forKey: .watermark)
        selfId = try c.decodeIfPresent(String.self, forKey: .selfId)
        selfName = try c.decodeIfPresent(String.self, forKey: .selfName)
        teamId = try c.decodeIfPresent(String.self, forKey: .teamId)
        version = Self.currentVersion
        if stored == nil { migrateFromFirstFormat() }
    }

    /// The first format kept DM messages addressed one by one. Each DM or group DM channel's newest
    /// addressed message becomes the conversation's addressed point; open messages all stay open.
    /// The ids stay in `addressed` too, so nothing addressed comes back.
    mutating func migrateFromFirstFormat() {
        for id in addressed.keys {
            guard let sep = id.lastIndex(of: ":") else { continue }
            let channel = String(id[..<sep]), ts = String(id[id.index(after: sep)...])
            guard channel.hasPrefix("D") || channel.hasPrefix("G"), let value = Double(ts) else { continue }
            if let current = dmAddressedUpTo[channel].flatMap(Double.init), current >= value { continue }
            dmAddressedUpTo[channel] = ts
        }
    }

    /// The list as the UI shows it.
    public var rows: [DisplayRow] { DisplayRow.build(openItems) }

    /// Whether a fetched message was already addressed.
    func isAddressed(_ item: Item) -> Bool {
        if addressed[item.id] != nil { return true }
        if item.isDirect, let point = dmAddressedUpTo[item.channelId].flatMap(Double.init) {
            return item.tsValue <= point
        }
        return false
    }

    /// Adds fetched messages that are neither open nor addressed. Returns the ones added.
    @discardableResult
    public mutating func merge(_ fetched: [Item]) -> [Item] {
        var known = Set(openItems.map(\.id))
        var added: [Item] = []
        for item in fetched where !known.contains(item.id) && !isAddressed(item) {
            known.insert(item.id)
            added.append(item)
        }
        openItems += added
        openItems.sort { $0.date < $1.date }
        return added
    }

    /// Marks a row addressed: a DM conversation up to its latest open message, or one mention.
    public mutating func markAddressed(_ rowId: DisplayRow.ID) -> AddressedAction? {
        let items = openItems.filter { DisplayRow.id(for: $0) == rowId }
        guard let first = items.first else { return nil }
        openItems.removeAll { DisplayRow.id(for: $0) == rowId }
        if first.isDirect {
            let channel = first.channelId
            let previous = dmAddressedUpTo[channel]
            let newest = items.max { $0.tsValue < $1.tsValue }!
            if previous.flatMap(Double.init).map({ $0 < newest.tsValue }) ?? true {
                dmAddressedUpTo[channel] = newest.ts
            }
            return AddressedAction(rowId: rowId, items: items, channelId: channel, previousPoint: previous)
        }
        for item in items { addressed[item.id] = item.date }
        return AddressedAction(rowId: rowId, items: items, channelId: nil, previousPoint: nil)
    }

    /// Undoes `markAddressed`.
    public mutating func restore(_ action: AddressedAction) {
        if let channel = action.channelId {
            dmAddressedUpTo[channel] = action.previousPoint
        } else {
            for item in action.items { addressed[item.id] = nil }
        }
        let open = Set(openItems.map(\.id))
        openItems += action.items.filter { !open.contains($0.id) }
        openItems.sort { $0.date < $1.date }
    }

    /// Forgets addressed ids and points far older than anything a fetch could return again.
    public mutating func pruneAddressed(keep: TimeInterval = 7 * 86400) {
        guard let watermark else { return }
        let cutoff = watermark.addingTimeInterval(-keep)
        addressed = addressed.filter { $0.value >= cutoff }
        dmAddressedUpTo = dmAddressedUpTo.filter { (Double($0.value) ?? .infinity) >= cutoff.timeIntervalSince1970 }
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

    /// The saved state, migrated to the current format. A file that cannot be read is moved
    /// aside (`state.unreadable-<unix time>.json`, never deleted) and Argo starts fresh.
    public func load(now: Date = Date()) -> ArgoState {
        guard let data = try? Data(contentsOf: url) else { return ArgoState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let state = try? decoder.decode(ArgoState.self, from: data) { return state }
        let aside = url.deletingLastPathComponent()
            .appendingPathComponent("state.unreadable-\(Int(now.timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: aside)
        return ArgoState()
    }

    public func save(_ state: ArgoState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: url, options: .atomic)
    }
}
