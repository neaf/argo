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

/// For tests and `--fake` runs.
public final class MemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Credentials?
    public init(_ value: Credentials? = nil) { self.value = value }
    public func load() throws -> Credentials? { lock.withLock { value } }
    public func save(_ credentials: Credentials) throws { lock.withLock { value = credentials } }
    public func delete() throws { lock.withLock { value = nil } }
}
