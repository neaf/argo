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

/// The list's state: open messages, what was addressed (so a re-read never brings it back), and
/// where each query's next read starts. Saved by `StateFile` (docs/Data files.md "State").
///
/// An item leaves only when the user marks it addressed; nothing ages out of `openItems`.
/// Mentions are addressed one message at a time (`addressed`). A DM conversation is addressed up
/// to a message ts (`dmAddressedUpTo`): only a later message brings it back.
public struct ListState: Codable, Sendable, Equatable {
    public static let currentVersion = 3

    /// The connection and Slack user this list belongs to.
    public var owner: ConnectionOwner?
    /// Messages waiting (DM and mention alike), oldest first.
    public var openItems: [Item] = []
    /// Addressed message id → message date, kept so overlapping reads skip them.
    public var addressed: [String: Date] = [:]
    /// DM channel id → ts of the latest message the user addressed in it.
    public var dmAddressedUpTo: [String: String] = [:]
    /// Per query, where its last read ended (`PollPlan.advance`).
    public var watermarks: [SlackQuery: Date] = [:]
    public var selfName: String?
    /// Slack team id (T…) from the Slack desktop app, for `slack://` links.
    public var teamId: String?

    public init(owner: ConnectionOwner? = nil) { self.owner = owner }

    /// The signed-in Slack user's id, once whoami has answered.
    public var selfId: String? { owner?.userId }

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

    /// Adds fetched messages that are neither open nor addressed; a message already open keeps
    /// its captured text. Returns the ones added.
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

    /// Forgets addressed ids and points far older than anything a read could return again. The
    /// oldest watermark counts, so a query held back at the page cap keeps what it may re-read.
    public mutating func prune(keep: TimeInterval = 7 * 86400) {
        guard let oldest = watermarks.values.min() else { return }
        let cutoff = oldest.addingTimeInterval(-keep)
        addressed = addressed.filter { $0.value >= cutoff }
        dmAddressedUpTo = dmAddressedUpTo.filter { (Double($0.value) ?? .infinity) >= cutoff.timeIntervalSince1970 }
    }

    // MARK: Version 3 file shape

    enum CodingKeys: String, CodingKey {
        case version, owner, openItems, addressed, dmAddressedUpTo, watermarks, selfName, teamId
    }

    /// Reads version 3 only; `StateFile` checks the version first and converts version 2.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c,
                                                   debugDescription: "state version \(version), expected \(Self.currentVersion)")
        }
        owner = try c.decodeIfPresent(ConnectionOwner.self, forKey: .owner)
        openItems = try c.decodeIfPresent([Item].self, forKey: .openItems) ?? []
        addressed = try c.decodeIfPresent([String: Date].self, forKey: .addressed) ?? [:]
        dmAddressedUpTo = try c.decodeIfPresent([String: String].self, forKey: .dmAddressedUpTo) ?? [:]
        // Keyed by the query's name, so the file reads `{"dms": …, "mentions": …}`; unknown
        // names are ignored.
        let marks = try c.decodeIfPresent([String: Date].self, forKey: .watermarks) ?? [:]
        watermarks = Dictionary(uniqueKeysWithValues: marks.compactMap { key, date in
            SlackQuery(rawValue: key).map { ($0, date) }
        })
        selfName = try c.decodeIfPresent(String.self, forKey: .selfName)
        teamId = try c.decodeIfPresent(String.self, forKey: .teamId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encodeIfPresent(owner, forKey: .owner)
        try c.encode(openItems, forKey: .openItems)
        try c.encode(addressed, forKey: .addressed)
        try c.encode(dmAddressedUpTo, forKey: .dmAddressedUpTo)
        try c.encode(Dictionary(uniqueKeysWithValues: watermarks.map { ($0.key.rawValue, $0.value) }), forKey: .watermarks)
        try c.encodeIfPresent(selfName, forKey: .selfName)
        try c.encodeIfPresent(teamId, forKey: .teamId)
    }
}
