import Foundation
import Security

/// What Argo keeps after login. Stored as one JSON blob.
public struct Credentials: Codable, Sendable, Equatable {
    public var clientId: String
    public var redirectURI: String
    public var tokenEndpoint: URL
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    /// The MCP address this login is for. Missing in logins saved before setup existed.
    public var resource: URL?

    public init(clientId: String, redirectURI: String, tokenEndpoint: URL, accessToken: String,
                refreshToken: String?, expiresAt: Date?, resource: URL? = nil) {
        self.clientId = clientId
        self.redirectURI = redirectURI
        self.tokenEndpoint = tokenEndpoint
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.resource = resource
    }
}

public protocol CredentialStore: Sendable {
    func load() throws -> Credentials?
    func save(_ credentials: Credentials) throws
    func delete() throws
}

/// Generic-password Keychain item, service `dev.argo.gateway`.
public struct KeychainCredentialStore: CredentialStore {
    public let service: String
    public let account: String

    public init(service: String = "dev.argo.gateway", account: String = "default") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func load() throws -> Credentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else {
            throw GatewayError.oauth("keychain read failed (\(status))")
        }
        return try JSONDecoder().decode(Credentials.self, from: data)
    }

    public func save(_ credentials: Credentials) throws {
        let data = try JSONEncoder().encode(credentials)
        // macOS's keychain prompt can't be worded by the app, but it names the item: the label
        // and kind say what Argo keeps there.
        let names: [String: Any] = [kSecAttrLabel as String: "Argo — Slack sign-in",
                                    kSecAttrDescription as String: "Slack / MCP gateway login"]
        let update = names.merging([kSecValueData as String: data]) { $1 }
        var status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery.merging(names) { $1 }
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw GatewayError.oauth("keychain write failed (\(status))") }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GatewayError.oauth("keychain delete failed (\(status))")
        }
    }
}

/// The login as a private JSON file, for local development builds only: without an Apple Team ID
/// the keychain ties an item to the exact build, so every rebuild would prompt. Folder 0700, file
/// 0600, written atomically; the permissions are set again on every write.
public struct FileCredentialStore: CredentialStore {
    public let url: URL

    public init(url: URL) { self.url = url }

    public func load() throws -> Credentials? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Credentials.self, from: Data(contentsOf: url))
    }

    public func save(_ credentials: Credentials) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let data = try JSONEncoder().encode(credentials)
        // Created 0600 before any byte lands, then renamed over the old file in one step.
        let temp = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw GatewayError.oauth("login file write failed")
        }
        guard rename(temp.path, url.path) == 0 else {
            try? fm.removeItem(at: temp)
            throw GatewayError.oauth("login file write failed (\(errno))")
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func delete() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}

/// Where this build keeps the login, fixed at build time. `scripts/bundle.sh` (a dev build) and
/// debug builds define `ARGO_DEV_LOGIN_FILE` and use the file; `scripts/bundle.sh --shared`
/// does not, and checks that the binary holds no file path. A dev build never reads the keychain:
/// that read would prompt.
public enum LoginStorage {
    #if ARGO_DEV_LOGIN_FILE
    public static let usesFile = true
    public static var store: CredentialStore {
        // Longer than 15 bytes on purpose: stored as plain text in the binary, which is what
        // `bundle.sh --shared` looks for.
        FileCredentialStore(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Argo/dev-login.json"))
    }
    #else
    public static let usesFile = false
    public static var store: CredentialStore { KeychainCredentialStore() }
    #endif
}

/// For tests and `--fake` runs.
public final class MemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Credentials?
    public init(_ value: Credentials? = nil) { self.value = value }
    public func load() throws -> Credentials? { lock.withLock { value } }
    public func save(_ credentials: Credentials) throws { lock.withLock { value = credentials } }
    public func delete() throws { lock.withLock { value = nil } }
}
