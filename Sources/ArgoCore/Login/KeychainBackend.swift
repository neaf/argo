import Foundation
import Security

/// The logins as one generic-password Keychain item (docs/Keychain and code signing.md "The
/// Keychain item"). The only code in Argo that calls `SecItem*`; only `LoginStorage` builds it,
/// and only in Keychain builds.
public struct KeychainBackend: LoginBackend {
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

    public func read() throws -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw LoginError.keychain("read", status) }
        return data
    }

    public func write(_ data: Data) throws {
        // The access prompt can't be worded by the app, but it names the item: the label and kind
        // say what Argo keeps there. Accessibility goes on update too, so an item added by an
        // older build gets it as well.
        let attributes: [String: Any] = [kSecAttrLabel as String: "Argo — Slack sign-in",
                                         kSecAttrDescription as String: "Slack / MCP gateway login",
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                         kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(baseQuery.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw LoginError.keychain("write", status) }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LoginError.keychain("delete", status) }
    }
}
