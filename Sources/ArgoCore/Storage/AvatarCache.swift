import Foundation

/// Profile photos on disk, keyed by Slack user id, in `ArgoPaths.avatars` (docs/Data files.md "Avatars"):
/// `<id>.<ext>` images and `index.json` (the photo URL, or "none", and when it was looked up).
///
/// A user is looked up again after a day, or when the photo file is gone. Users with no photo
/// (Gravatar defaults, a profile without one) are cached as "none" for a day too. A lookup that
/// failed (rejected call, rate limit, no answer) changes nothing and is asked again at the next
/// refresh. The system sender `U00` and non-user ids are never looked up.
public actor AvatarCache {
    public struct Entry: Codable, Equatable, Sendable {
        /// The sized (72 px) photo URL; nil = no photo.
        public var url: URL?
        public var checked: Date
        /// File name inside the cache folder, once downloaded.
        public var file: String?
    }

    public typealias Lookup = @Sendable ([String]) async throws -> [String: AvatarLookup.Result]

    public static let refreshAfter: TimeInterval = 86400
    /// Gateway executes per `refresh` call, so a first run with many senders spreads over polls.
    public static let maxBatchesPerRefresh = 5

    private let directory: URL
    private let lookup: Lookup
    private let transport: HTTPTransport
    private let now: @Sendable () -> Date
    private var index: [String: Entry]

    /// `directory` and `transport` have no defaults, so a test that leaves one out does not
    /// compile instead of writing the real folder or downloading.
    public init(directory: URL, lookup: @escaping Lookup,
                transport: HTTPTransport, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.lookup = lookup
        self.transport = transport
        self.now = now
        let data = try? Data(contentsOf: directory.appendingPathComponent("index.json"))
        index = data.flatMap { try? Self.decoder.decode([String: Entry].self, from: $0) } ?? [:]
    }

    /// Deletes every photo and `index.json`: the connection they were fetched for ended.
    public func removeAll() {
        index = [:]
        try? FileManager.default.removeItem(at: directory)
    }

    /// Ids worth asking Slack about: user ids, not the system sender. Only `U` and capitals or
    /// digits: the id becomes a file name, and ids also come from a `state.json` anyone can edit.
    public static func isLookupable(_ id: String) -> Bool {
        id != "U00" && id.wholeMatch(of: #/U[A-Z0-9]+/#) != nil
    }

    /// Whether `id` needs a lookup now.
    static func isStale(_ entry: Entry?, fileExists: Bool, now: Date) -> Bool {
        guard let entry else { return true }
        if now.timeIntervalSince(entry.checked) >= refreshAfter { return true }
        return entry.url != nil && !fileExists
    }

    /// Photo files on disk, by user id.
    public func files() -> [String: URL] {
        var out: [String: URL] = [:]
        for (id, entry) in index {
            guard let url = fileURL(entry) else { continue }
            if FileManager.default.fileExists(atPath: url.path) { out[id] = url }
        }
        return out
    }

    /// The entry's photo file inside the cache folder. A name from a hand-edited `index.json`
    /// that would leave the folder counts as no file.
    private func fileURL(_ entry: Entry?) -> URL? {
        guard let name = entry?.file, !name.isEmpty, !name.contains("/"), name != "..", name != "." else { return nil }
        return directory.appendingPathComponent(name)
    }

    /// Looks up and downloads what is missing or stale among `ids`. Returns the photo files.
    /// A failed lookup, or a failed batch, leaves the entry for the next call.
    public func refresh(_ ids: [String]) async -> [String: URL] {
        let date = now()
        var seen = Set<String>()
        let due = ids.filter { id in
            guard Self.isLookupable(id), seen.insert(id).inserted else { return false }
            return Self.isStale(index[id], fileExists: fileExists(index[id]), now: date)
        }
        var changed = false
        for start in stride(from: 0, to: min(due.count, Self.maxBatchesPerRefresh * CodeMode.maxParallelCalls),
                            by: CodeMode.maxParallelCalls) {
            let batch = Array(due[start..<min(start + CodeMode.maxParallelCalls, due.count)])
            guard let found = try? await lookup(batch) else { break }
            for id in batch {
                switch found[id] {
                case .photo(let url)?: await apply(id, url: url, at: date)
                case .some(AvatarLookup.Result.none): await apply(id, url: nil, at: date)
                case .failed?, nil: continue
                }
                changed = true
            }
        }
        if changed { saveIndex() }
        return files()
    }

    private func apply(_ id: String, url: URL?, at date: Date) async {
        let old = index[id]
        guard let url else {
            removeFile(old)
            index[id] = Entry(url: nil, checked: date, file: nil)
            return
        }
        if old?.url == url, fileExists(old) {
            index[id]?.checked = date
            return
        }
        do {
            let request = URLRequest.gateway(url, timeout: RequestTimeout.avatarDownload)
            let (data, response) = try await transport.send(request)
            switch response.statusCode {
            case 200 where !data.isEmpty:
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let name = "\(id).\(url.pathExtension.isEmpty ? "img" : url.pathExtension.lowercased())"
                if let oldName = old?.file, oldName != name { removeFile(old) }
                try data.write(to: directory.appendingPathComponent(name), options: .atomic)
                index[id] = Entry(url: url, checked: date, file: name)
            case 404, 403, 410:
                // A fresh URL that is already gone: no photo until the next daily lookup.
                removeFile(old)
                index[id] = Entry(url: nil, checked: date, file: nil)
            default:
                break  // try again on the next refresh
            }
        } catch {
            // Network trouble: keep what we had, retry next time.
        }
    }

    private func fileExists(_ entry: Entry?) -> Bool {
        guard let url = fileURL(entry) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func removeFile(_ entry: Entry?) {
        guard let url = fileURL(entry) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func saveIndex() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(index).write(to: directory.appendingPathComponent("index.json"), options: .atomic)
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
}
