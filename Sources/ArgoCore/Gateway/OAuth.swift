import CryptoKit
import Foundation

public struct AuthServerMetadata: Codable, Sendable, Equatable {
    public var authorizationEndpoint: URL
    public var tokenEndpoint: URL
    public var registrationEndpoint: URL?

    enum CodingKeys: String, CodingKey {
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case registrationEndpoint = "registration_endpoint"
    }
}

public struct PKCE: Sendable {
    public let verifier: String
    public let challenge: String

    public init(verifier: String) {
        self.verifier = verifier
        self.challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded()
    }

    public static func random() -> PKCE { PKCE(verifier: randomToken(bytes: 32)) }
}

func randomToken(bytes count: Int) -> String {
    var generator = SystemRandomNumberGenerator()
    return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).base64URLEncoded()
}

struct TokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Double?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

/// OAuth 2.1 against the gateway: discovery, dynamic client registration, PKCE S256 with a
/// loopback redirect, and refresh. Tokens live only in the `CredentialStore`.
public actor OAuthClient {
    public let resource: URL
    private let transport: HTTPTransport
    private let store: CredentialStore
    private var refreshTask: Task<Credentials, Error>?

    public init(resource: URL, transport: HTTPTransport = URLSessionTransport(), store: CredentialStore) {
        self.resource = resource
        self.transport = transport
        self.store = store
    }

    public var isSignedIn: Bool { (try? store.load()) != nil }

    public func signOut() throws { try store.delete() }

    // MARK: Discovery

    public func discover() async throws -> AuthServerMetadata {
        let issuer = await issuer()
        if let meta = await metadata(issuer: issuer) { return meta }
        let base = Self.origin(of: issuer)
        return AuthServerMetadata(authorizationEndpoint: base.appendingPathComponent("authorize"),
                                  tokenEndpoint: base.appendingPathComponent("token"),
                                  registrationEndpoint: base.appendingPathComponent("register"))
    }

    /// The authorization server metadata the server really publishes, without `discover()`'s
    /// fallback paths (the setup check uses it to tell an MCP server from any other host).
    public func publishedMetadata() async -> AuthServerMetadata? {
        await metadata(issuer: await issuer())
    }

    /// The first authorization server named by the protected-resource metadata, else the origin.
    private func issuer() async -> URL {
        let origin = Self.origin(of: resource)
        let prmURL = origin.appendingPathComponent(".well-known/oauth-protected-resource" + resource.path)
        if case let (data, response)? = try? await transport.send(URLRequest(url: prmURL)), response.statusCode == 200,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let first = (json["authorization_servers"] as? [String])?.first, let url = URL(string: first) {
            return url
        }
        return origin
    }

    private func metadata(issuer: URL) async -> AuthServerMetadata? {
        let asURL = Self.origin(of: issuer).appendingPathComponent(
            ".well-known/oauth-authorization-server" + (issuer.path == "/" ? "" : issuer.path))
        if case let (data, response)? = try? await transport.send(URLRequest(url: asURL)), response.statusCode == 200,
           let meta = try? JSONDecoder().decode(AuthServerMetadata.self, from: data) {
            return meta
        }
        return nil
    }

    static func origin(of url: URL) -> URL {
        var comps = URLComponents()
        comps.scheme = url.scheme
        comps.host = url.host
        comps.port = url.port
        comps.path = "/"
        return comps.url!
    }

    // MARK: Login

    /// Full browser login. `openBrowser` is called with the authorize URL; `beforeSave` runs once
    /// the gateway answered, right before the first keychain write (setup explains the prompt).
    @discardableResult
    public func login(openBrowser: @Sendable (URL) -> Void,
                      beforeSave: @Sendable () async -> Void = {}) async throws -> Credentials {
        let meta = try await discover()
        let server = LoopbackServer()
        let port = try await server.start()
        defer { server.stop() }
        let redirectURI = "http://127.0.0.1:\(port)/callback"
        let clientId = try await register(meta: meta, redirectURI: redirectURI)
        let pkce = PKCE.random()
        let state = randomToken(bytes: 16)
        let url = authorizeURL(meta: meta, clientId: clientId, redirectURI: redirectURI, pkce: pkce, state: state)
        openBrowser(url)
        let query = try await server.waitForCallback()
        if let error = query["error"] {
            throw GatewayError.oauth("authorization denied: \(error) \(query["error_description"] ?? "")")
        }
        guard query["state"] == state else { throw GatewayError.oauth("state mismatch") }
        guard let code = query["code"], !code.isEmpty else { throw GatewayError.oauth("no code in redirect") }
        return try await exchange(code: code, meta: meta, clientId: clientId, redirectURI: redirectURI, pkce: pkce,
                                  beforeSave: beforeSave)
    }

    func register(meta: AuthServerMetadata, redirectURI: String) async throws -> String {
        guard let endpoint = meta.registrationEndpoint else { throw GatewayError.oauth("no registration endpoint") }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_name": "Argo",
            "redirect_uris": [redirectURI],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
        ])
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clientId = json["client_id"] as? String else {
            throw GatewayError.oauth("client registration failed (HTTP \(response.statusCode))")
        }
        return clientId
    }

    func authorizeURL(meta: AuthServerMetadata, clientId: String, redirectURI: String, pkce: PKCE, state: String) -> URL {
        var comps = URLComponents(url: meta.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        comps.queryItems = (comps.queryItems ?? []) + [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "resource", value: resource.absoluteString),
        ]
        return comps.url!
    }

    func exchange(code: String, meta: AuthServerMetadata, clientId: String, redirectURI: String, pkce: PKCE,
                  beforeSave: @Sendable () async -> Void = {}) async throws -> Credentials {
        let token = try await tokenRequest(meta.tokenEndpoint, [
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirectURI),
            ("client_id", clientId), ("code_verifier", pkce.verifier), ("resource", resource.absoluteString),
        ])
        let creds = Credentials(clientId: clientId, redirectURI: redirectURI, tokenEndpoint: meta.tokenEndpoint,
                                accessToken: token.accessToken, refreshToken: token.refreshToken,
                                expiresAt: token.expiresIn.map { Date().addingTimeInterval($0) },
                                resource: resource)
        await beforeSave()
        try store.save(creds)
        return creds
    }

    private func tokenRequest(_ endpoint: URL, _ fields: [(String, String)]) async throws -> TokenResponse {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = formEncode(fields)
        let (data, response) = try await transport.send(request)
        guard response.statusCode == 200 else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let error = json?["error"] as? String ?? "HTTP \(response.statusCode)"
            if error == "invalid_grant" || error == "invalid_client" || response.statusCode == 401 {
                throw GatewayError.signedOut
            }
            throw GatewayError.oauth("token request failed: \(error)")
        }
        do { return try JSONDecoder().decode(TokenResponse.self, from: data) } catch {
            throw GatewayError.oauth("unreadable token response")
        }
    }

    // MARK: Tokens

    /// A usable access token, refreshing first if it expires within a minute.
    public func accessToken() async throws -> String {
        guard let creds = try store.load() else { throw GatewayError.signedOut }
        if let expiresAt = creds.expiresAt, expiresAt.timeIntervalSinceNow < 60, creds.refreshToken != nil {
            return try await refresh().accessToken
        }
        return creds.accessToken
    }

    /// Forces a refresh (after a 401). Concurrent callers share one request.
    @discardableResult
    public func refresh() async throws -> Credentials {
        if let task = refreshTask { return try await task.value }
        let task = Task { try await self.performRefresh() }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func performRefresh() async throws -> Credentials {
        guard var creds = try store.load() else { throw GatewayError.signedOut }
        guard let refreshToken = creds.refreshToken else { throw GatewayError.signedOut }
        let token: TokenResponse
        do {
            token = try await tokenRequest(creds.tokenEndpoint, [
                ("grant_type", "refresh_token"), ("refresh_token", refreshToken),
                ("client_id", creds.clientId), ("resource", resource.absoluteString),
            ])
        } catch GatewayError.signedOut {
            try? store.delete()
            throw GatewayError.signedOut
        }
        creds.accessToken = token.accessToken
        creds.refreshToken = token.refreshToken ?? refreshToken
        creds.expiresAt = token.expiresIn.map { Date().addingTimeInterval($0) }
        try store.save(creds)
        return creds
    }
}
