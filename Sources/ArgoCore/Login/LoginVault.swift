import Foundation

/// Where the stored blob of logins lives: a Keychain item or a private file
/// (docs/Keychain and code signing.md). Backends move bytes only; `LoginVault` owns the format.
public protocol LoginBackend: Sendable {
    func read() throws -> Data?
    func write(_ data: Data) throws
    func delete() throws
}

/// Every gateway login Argo holds, keyed by the MCP endpoint it was issued for, so a token only
/// ever goes to its own gateway and a sign-in at one gateway never replaces another's login.
///
/// Stored as one blob, `{"version":1,"logins":{"<endpoint>":Credentials}}`. The single-login
/// blob older builds wrote reads as one entry keyed by its `resource` (docs/Keychain and code
/// signing.md "Stored logins"). An actor, so Keychain and file I/O never block the main thread
/// and every read-modify-write runs alone.
public actor LoginVault {
    static let version = 1

    private let backend: LoginBackend
    /// Bumped by `delete`: a save that started before it (a refresh or a sign-in still running)
    /// must not bring the login back.
    private var generations: [String: Int] = [:]

    public init(backend: LoginBackend) { self.backend = backend }

    /// The login for exactly this endpoint, or nil. A login for another endpoint is never returned.
    public func load(_ endpoint: URL) throws -> Credentials? {
        try read()[endpoint.absoluteString]
    }

    /// Every endpoint with a stored login, sorted.
    public func endpoints() throws -> [URL] {
        try read().keys.sorted().compactMap(URL.init(string:))
    }

    /// Stores a login under its `resource`; other endpoints' logins stay.
    public func save(_ credentials: Credentials) throws {
        guard let endpoint = credentials.resource else { throw LoginError.noEndpoint }
        var logins: [String: Credentials]
        do {
            logins = try read()
        } catch LoginError.unreadable {
            logins = [:]  // a damaged blob holds no usable login; the new sign-in replaces it
        }
        logins[endpoint.absoluteString] = credentials
        try write(logins)
    }

    /// Stores a login only when its endpoint was not deleted since `generation(_:)` gave
    /// `generation`. Returns false, writing nothing, when it was.
    public func save(_ credentials: Credentials, ifGeneration generation: Int) throws -> Bool {
        guard let endpoint = credentials.resource else { throw LoginError.noEndpoint }
        guard self.generation(endpoint) == generation else { return false }
        try save(credentials)
        return true
    }

    /// Removes this endpoint's login and keeps the others. Deleting nothing is fine. A damaged
    /// blob holds no usable login, so it goes as a whole: Sign Out never gets stuck on it.
    public func delete(_ endpoint: URL) throws {
        let key = endpoint.absoluteString
        generations[key, default: 0] += 1
        var logins: [String: Credentials]
        do {
            logins = try read()
        } catch LoginError.unreadable {
            return try backend.delete()
        }
        guard logins.removeValue(forKey: key) != nil else { return }
        try write(logins)
    }

    /// Changes each time this endpoint's login is deleted.
    public func generation(_ endpoint: URL) -> Int { generations[endpoint.absoluteString, default: 0] }

    // MARK: Format

    private struct Blob: Codable {
        var version: Int
        var logins: [String: Credentials]
    }

    private func read() throws -> [String: Credentials] {
        guard let data = try backend.read() else { return [:] }
        return try Self.decode(data)
    }

    static func decode(_ data: Data) throws -> [String: Credentials] {
        struct Head: Decodable { var version: Int? }
        let decoder = JSONDecoder()
        if let v = (try? decoder.decode(Head.self, from: data))?.version, v > version {
            throw LoginError.newerVersion(v)
        }
        if let blob = try? decoder.decode(Blob.self, from: data) { return blob.logins }
        // The single login older builds stored. One without `resource` predates guided setup:
        // nothing says which gateway it is for, so it is not used.
        if let single = try? decoder.decode(Credentials.self, from: data) {
            guard let endpoint = single.resource else { return [:] }
            return [endpoint.absoluteString: single]
        }
        throw LoginError.unreadable
    }

    private func write(_ logins: [String: Credentials]) throws {
        guard !logins.isEmpty else { return try backend.delete() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try backend.write(encoder.encode(Blob(version: Self.version, logins: logins)))
    }
}

/// Where this build keeps its logins, fixed at build time (docs/Keychain and code signing.md
/// "Choosing the storage at build time"). A file build never builds a `KeychainBackend`, so it
/// never reads the Keychain: that read alone would prompt.
public enum LoginStorage {
    public enum Kind: String, Sendable { case file, keychain }

    #if ARGO_DEV_LOGIN_FILE
    public static let kind = Kind.file
    #else
    public static let kind = Kind.keychain
    #endif

    /// The vault on this build's storage. Only the composition roots call it.
    public static func vault(paths: ArgoPaths) -> LoginVault {
        switch kind {
        case .file: LoginVault(backend: FileBackend(url: paths.devLogin))
        case .keychain: LoginVault(backend: KeychainBackend())
        }
    }
}

/// Logins in memory only: tests, and the address check that needs an OAuth client but no login.
public final class MemoryBackend: LoginBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    public init() {}
    public func read() throws -> Data? { lock.withLock { data } }
    public func write(_ data: Data) throws { lock.withLock { self.data = data } }
    public func delete() throws { lock.withLock { data = nil } }
}
