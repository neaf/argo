import Foundation

/// What `StateFile.load(owner:)` found.
public enum StateLoad: Equatable, Sendable {
    /// A list for this owner (a version 2 file is converted on the way in).
    case loaded(ListState)
    /// No file yet.
    case fresh
    /// The file belonged to another endpoint or Slack user (`previous`, nil when it named none):
    /// that connection ended, so the file was deleted and the list starts fresh.
    case otherOwner(previous: ConnectionOwner?)
    /// The file did not decode; it was moved to the URL, never deleted.
    case unreadable(movedTo: URL)
    /// The file comes from a newer Argo. It stays untouched and this run saves nothing.
    case newerVersion(Int)
    /// The file could not be read or moved aside. This run saves nothing, so it is not overwritten.
    case failed(String)
}

public enum StorageError: Error, Equatable, CustomStringConvertible {
    /// Saving is off: the file on disk is newer or could not be read (`StateLoad`).
    case readOnly
    case io(String)

    public var description: String {
        switch self {
        case .readOnly: "the saved list is kept read-only"
        case .io(let text): text
        }
    }
}

/// `state.json` (docs/Data files.md "State"). An actor, so encoding and the atomic write run off
/// the main thread. Writes version 3; reads version 3 and, once, version 2.
public actor StateFile {
    public let url: URL
    private let now: @Sendable () -> Date
    private var readOnly = false
    private var revoked = false

    /// `url` has no default, so nothing reaches the real data folder by accident.
    public init(url: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.url = url
        self.now = now
    }

    /// The saved list for `owner`. Another owner's file is deleted and the list starts fresh;
    /// a version 2 file belongs to `owner.endpoint` and to the Slack user it names.
    public func load(owner: ConnectionOwner) -> StateLoad {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .fresh
        } catch {
            readOnly = true
            return .failed(String(describing: error))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let version = (try? decoder.decode(VersionProbe.self, from: data))?.version
        var state: ListState
        switch version {
        case ListState.currentVersion?:
            guard let decoded = try? decoder.decode(ListState.self, from: data) else { return moveAside("unreadable") }
            state = decoded
        case 2?:
            guard let old = try? decoder.decode(Version2.self, from: data) else { return moveAside("unreadable") }
            state = old.converted(endpoint: owner.endpoint)
        case let newer? where newer > ListState.currentVersion:
            readOnly = true
            return .newerVersion(newer)
        default:
            // No version (the first format, no longer read), an older one, or not a state file.
            return moveAside("unreadable")
        }
        guard let saved = state.owner, saved.accepts(owner) else {
            removeFile()
            return .otherOwner(previous: state.owner)
        }
        if state.owner?.userId == nil { state.owner?.userId = owner.userId }
        return .loaded(state)
    }

    /// Writes the list as version 3: pretty, sorted keys, dates as unix seconds, atomic.
    /// Does nothing after `revoke()`.
    public func save(_ state: ListState) throws {
        guard !revoked else { return }
        guard !readOnly else { throw StorageError.readOnly }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(state)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw StorageError.io(String(describing: error))
        }
    }

    /// Deletes the file: its connection ended (Sign Out, or another Slack user signed in).
    /// Returns whether there was one. A file that cannot be deleted stays until the next save
    /// replaces it.
    @discardableResult
    public func delete() -> Bool {
        guard !revoked, !readOnly, FileManager.default.fileExists(atPath: url.path) else { return false }
        removeFile()
        return true
    }

    /// Deletes the `state.set-aside-*.json` files an older Argo kept in `folder` when a
    /// connection ended. Returns how many went.
    @discardableResult
    public static func removeSetAsideFiles(in folder: URL) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var removed = 0
        for name in names where name.hasPrefix("state.set-aside-") && name.hasSuffix(".json") {
            if (try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))) != nil { removed += 1 }
        }
        return removed
    }

    /// After this, `save` and `delete` do nothing: the list that owned this file was replaced.
    public func revoke() { revoked = true }

    private func removeFile() { try? FileManager.default.removeItem(at: url) }

    private func moveAside(_ label: String) -> StateLoad {
        do {
            return .unreadable(movedTo: try move(to: label))
        } catch {
            readOnly = true
            return .failed(String(describing: error))
        }
    }

    /// `state.<label>-<unix time>.json` next to the file; `-2`, `-3`… when that name is taken.
    private func move(to label: String) throws -> URL {
        let folder = url.deletingLastPathComponent()
        let stamp = Int(now().timeIntervalSince1970)
        var aside = folder.appendingPathComponent("state.\(label)-\(stamp).json")
        var n = 2
        while FileManager.default.fileExists(atPath: aside.path) {
            aside = folder.appendingPathComponent("state.\(label)-\(stamp)-\(n).json")
            n += 1
        }
        try FileManager.default.moveItem(at: url, to: aside)
        return aside
    }
}

private struct VersionProbe: Decodable { var version: Int? }

/// The version 2 file: one watermark for both queries and no owner.
private struct Version2: Decodable {
    var openItems: [Item]?
    var addressed: [String: Date]?
    var dmAddressedUpTo: [String: String]?
    var watermark: Date?
    var selfId: String?
    var selfName: String?
    var teamId: String?

    func converted(endpoint: URL) -> ListState {
        var state = ListState(owner: ConnectionOwner(endpoint: endpoint, userId: selfId))
        state.openItems = openItems ?? []
        state.addressed = addressed ?? [:]
        state.dmAddressedUpTo = dmAddressedUpTo ?? [:]
        if let watermark {
            for query in SlackQuery.allCases { state.watermarks[query] = watermark }
        }
        state.selfName = selfName
        state.teamId = teamId
        return state
    }
}
