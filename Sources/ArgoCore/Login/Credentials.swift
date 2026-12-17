import Foundation

/// One gateway login: what Argo keeps after a browser sign-in (docs/Keychain and code signing.md
/// "The Keychain item").
public struct Credentials: Codable, Sendable, Equatable {
    public var clientId: String
    public var redirectURI: String
    public var tokenEndpoint: URL
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    /// The MCP endpoint this login was issued for; its token goes to that endpoint only. Missing
    /// in logins saved by builds from before guided setup, which Argo no longer uses.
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

/// Why a login could not be read or written. The text never holds a token.
public enum LoginError: Error, Equatable, Sendable, CustomStringConvertible {
    /// A Keychain call failed with this status.
    case keychain(String, Int32)
    /// The login file could not be written.
    case file(String)
    /// The stored logins are not in a shape Argo knows.
    case unreadable
    /// The stored logins come from a newer Argo; they are left as they are.
    case newerVersion(Int)
    /// A login without the endpoint it belongs to cannot be stored.
    case noEndpoint

    public var description: String {
        switch self {
        case .keychain(let action, let status): "keychain \(action) failed (\(status))"
        case .file(let text): "login file: \(text)"
        case .unreadable: "the saved login can't be read"
        case .newerVersion(let v): "the saved login is from a newer Argo (version \(v))"
        case .noEndpoint: "a login without its gateway address can't be saved"
        }
    }
}
