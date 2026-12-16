import Foundation
import Testing
@testable import ArgoCore

let mcpURL = URL(string: "https://gw.example/mcp")!

@Suite struct OAuthTests {
    /// Expected value from `openssl dgst -sha256 -binary | base64` with the URL-safe alphabet, no padding.
    @Test func pkceChallengeIsBase64URLSHA256() {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mJ92IqVd8ESDvKcJ88jxeY5WCMs7oY")
        #expect(pkce.challenge == "h-U7D4e8nEbiLRQpRt3nhGG6DYj0mEsDWRGE8oPyMao")
        #expect(PKCE.random().verifier.count >= 43)
    }

    @Test func discoveryFollowsMetadata() async throws {
        let transport = StubTransport { req in
            switch req.url!.path {
            case "/.well-known/oauth-protected-resource/mcp":
                return (200, [:], json(["resource": "https://gw.example/mcp", "authorization_servers": ["https://gw.example"]]))
            case "/.well-known/oauth-authorization-server":
                return (200, [:], json(["authorization_endpoint": "https://gw.example/authorize",
                                        "token_endpoint": "https://gw.example/token",
                                        "registration_endpoint": "https://gw.example/register"]))
            default: return (404, [:], Data())
            }
        }
        let meta = try await OAuthClient(resource: mcpURL, transport: transport, store: MemoryCredentialStore()).discover()
        #expect(meta.tokenEndpoint.absoluteString == "https://gw.example/token")
        #expect(meta.registrationEndpoint?.absoluteString == "https://gw.example/register")
    }

    @Test func discoveryFallsBackToDefaultPaths() async throws {
        let transport = StubTransport { _ in (404, [:], Data()) }
        let meta = try await OAuthClient(resource: mcpURL, transport: transport, store: MemoryCredentialStore()).discover()
        #expect(meta.authorizationEndpoint.absoluteString == "https://gw.example/authorize")
    }

    /// Full login against a stub server; the "browser" follows the redirect to the real loopback listener.
    @Test func loginRegistersAuthorizesAndStoresTokens() async throws {
        let transport = StubTransport { req in
            switch req.url!.path {
            case "/register":
                let body = bodyJSON(req)
                guard body["token_endpoint_auth_method"] as? String == "none",
                      (body["redirect_uris"] as? [String])?.first?.hasPrefix("http://127.0.0.1:") == true
                else { return (400, [:], Data()) }
                return (201, [:], json(["client_id": "client-xyz"]))
            case "/token":
                let form = formBody(req)
                guard form["grant_type"] == "authorization_code", form["code"] == "code-123",
                      form["client_id"] == "client-xyz", form["code_verifier"]?.isEmpty == false,
                      form["resource"] == mcpURL.absoluteString
                else { return (400, [:], json(["error": "invalid_request"])) }
                return (200, [:], json(["access_token": "at-1", "refresh_token": "rt-1", "expires_in": 3600, "token_type": "Bearer"]))
            default: return (404, [:], Data())
            }
        }
        let store = MemoryCredentialStore()
        let client = OAuthClient(resource: mcpURL, transport: transport, store: store)
        let opened = OpenedURL()
        let creds = try await client.login { url in
            opened.set(url)
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            let q = Dictionary(uniqueKeysWithValues: comps.queryItems!.map { ($0.name, $0.value ?? "") })
            let redirect = URL(string: "\(q["redirect_uri"]!)?code=code-123&state=\(q["state"]!)")!
            Task { _ = try? await URLSession.shared.data(from: redirect) }
        }
        #expect(creds.accessToken == "at-1")
        #expect(try store.load()?.refreshToken == "rt-1")
        #expect(try store.load()?.clientId == "client-xyz")
        let q = URLComponents(url: try #require(opened.value), resolvingAgainstBaseURL: false)!.queryItems!
        #expect(q.contains(URLQueryItem(name: "code_challenge_method", value: "S256")))
        #expect(q.contains(URLQueryItem(name: "response_type", value: "code")))
        #expect(q.contains(URLQueryItem(name: "resource", value: mcpURL.absoluteString)))
    }

    @Test func refreshKeepsOldRefreshTokenWhenNotRotated() async throws {
        let store = MemoryCredentialStore(sampleCredentials())
        let transport = StubTransport { req in
            formBody(req)["grant_type"] == "refresh_token" && formBody(req)["refresh_token"] == "refresh-1"
                ? (200, [:], json(["access_token": "access-2", "expires_in": 60]))
                : (400, [:], json(["error": "invalid_request"]))
        }
        let client = OAuthClient(resource: mcpURL, transport: transport, store: store)
        try await client.refresh()
        #expect(try store.load()?.accessToken == "access-2")
        #expect(try store.load()?.refreshToken == "refresh-1")
    }

    @Test func expiredTokenRefreshesBeforeUse() async throws {
        let store = MemoryCredentialStore(sampleCredentials(expiresAt: Date().addingTimeInterval(10)))
        let transport = StubTransport { _ in (200, [:], json(["access_token": "fresh", "refresh_token": "r2", "expires_in": 3600])) }
        let token = try await OAuthClient(resource: mcpURL, transport: transport, store: store).accessToken()
        #expect(token == "fresh")
        #expect(try store.load()?.refreshToken == "r2")
    }

    @Test func invalidGrantSignsOut() async throws {
        let store = MemoryCredentialStore(sampleCredentials())
        let transport = StubTransport { _ in (400, [:], json(["error": "invalid_grant"])) }
        let client = OAuthClient(resource: mcpURL, transport: transport, store: store)
        await #expect(throws: GatewayError.signedOut) { try await client.refresh() }
        #expect(try store.load() == nil)
    }

    @Test func noCredentialsIsSignedOut() async {
        let client = OAuthClient(resource: mcpURL, transport: StubTransport { _ in (500, [:], Data()) }, store: MemoryCredentialStore())
        await #expect(throws: GatewayError.signedOut) { _ = try await client.accessToken() }
    }
}

final class OpenedURL: @unchecked Sendable {
    private let lock = NSLock()
    private var url: URL?
    func set(_ url: URL) { lock.withLock { self.url = url } }
    var value: URL? { lock.withLock { url } }
}

@Suite struct LoopbackTests {
    @Test func returnsCallbackQueryAndIgnoresOtherPaths() async throws {
        let server = LoopbackServer()
        let port = try await server.start()
        defer { server.stop() }
        #expect(port > 0)
        let (_, other) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/favicon.ico")!)
        #expect((other as? HTTPURLResponse)?.statusCode == 404)
        let (body, ok) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/callback?code=a%20b&state=s")!)
        #expect((ok as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: body, as: UTF8.self).contains("signed in"))
        let query = try await server.waitForCallback(timeout: 5)
        #expect(query == ["code": "a b", "state": "s"])
    }
}

@Suite struct MCPTests {
    @Test func sseParsing() {
        let data = Data("event: message\ndata: {\"a\":1}\n\nid: 2\ndata: {\"b\":\ndata: 2}\n\n".utf8)
        #expect(SSE.events(in: data) == ["{\"a\":1}", "{\"b\":\n2}"])
    }

    /// Stub gateway: initialize answers JSON with a session id, tools/call answers SSE.
    func gateway(expiring: Bool = false, unauthorizedOnce: Bool = false) -> (StubTransport, MemoryCredentialStore) {
        let state = GatewayStubState(unauthorizedOnce: unauthorizedOnce, expiring: expiring)
        let transport = StubTransport { req in
            if req.url!.path == "/token" {
                return (200, [:], json(["access_token": "access-2", "expires_in": 3600]))
            }
            let body = bodyJSON(req)
            let method = body["method"] as? String ?? ""
            let auth = req.value(forHTTPHeaderField: "Authorization") ?? ""
            if state.takeUnauthorized(), auth == "Bearer access-1" {
                return (401, ["WWW-Authenticate": "Bearer error=\"invalid_token\""], Data())
            }
            switch method {
            case "initialize":
                return (200, ["Content-Type": "application/json", "Mcp-Session-Id": state.newSession()],
                        json(["jsonrpc": "2.0", "id": body["id"]!, "result": ["protocolVersion": "2025-06-18", "capabilities": [String: Any]()]]))
            case "notifications/initialized":
                return (202, [:], Data())
            case "tools/call":
                if state.takeExpired() { return (404, [:], Data()) }
                guard req.value(forHTTPHeaderField: "Mcp-Session-Id") == state.session else { return (400, [:], Data()) }
                let reply = json(["jsonrpc": "2.0", "id": body["id"]!,
                                  "result": ["content": [["type": "text", "text": "hello "], ["type": "text", "text": "world"]]]])
                return (200, ["Content-Type": "text/event-stream"],
                        Data("event: message\ndata: \(String(decoding: reply, as: UTF8.self))\n\n".utf8))
            default:
                return (400, [:], Data())
            }
        }
        return (transport, MemoryCredentialStore(sampleCredentials()))
    }

    func client(_ transport: StubTransport, _ store: MemoryCredentialStore) -> MCPClient {
        MCPClient(endpoint: mcpURL, auth: OAuthClient(resource: mcpURL, transport: transport, store: store), transport: transport)
    }

    @Test func initializeThenCallWithSessionAndSSE() async throws {
        let (transport, store) = gateway()
        let mcp = client(transport, store)
        let text = try await mcp.callTool("portal_list_servers", arguments: [:])
        #expect(text == "hello world")
        let methods = transport.recorded.map { bodyJSON($0)["method"] as? String ?? "" }
        #expect(methods == ["initialize", "notifications/initialized", "tools/call"])
        let call = try #require(transport.recorded.last)
        #expect(call.value(forHTTPHeaderField: "Accept") == "application/json, text/event-stream")
        #expect(call.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2025-06-18")
        #expect(call.value(forHTTPHeaderField: "Authorization") == "Bearer access-1")
        _ = try await mcp.callTool("portal_list_servers", arguments: [:])
        #expect(transport.recorded.count == 4)
    }

    @Test func refreshesOnceOn401() async throws {
        let (transport, store) = gateway(unauthorizedOnce: true)
        let text = try await client(transport, store).callTool("x", arguments: [:])
        #expect(text == "hello world")
        #expect(try store.load()?.accessToken == "access-2")
        #expect(transport.recorded.contains { $0.url!.path == "/token" })
    }

    @Test func reinitializesWhenSessionExpires() async throws {
        let (transport, store) = gateway(expiring: true)
        let mcp = client(transport, store)
        _ = try await mcp.callTool("x", arguments: [:])
        let text = try await mcp.callTool("x", arguments: [:])
        #expect(text == "hello world")
        let methods = transport.recorded.map { bodyJSON($0)["method"] as? String ?? "" }
        #expect(methods.filter { $0 == "initialize" }.count == 2)
    }

    @Test func toolErrorThrows() async throws {
        let transport = StubTransport { req in
            let body = bodyJSON(req)
            switch body["method"] as? String {
            case "initialize": return (200, ["Content-Type": "application/json"], json(["jsonrpc": "2.0", "id": body["id"]!, "result": [String: Any]()]))
            case "tools/call": return (200, ["Content-Type": "application/json"], json(["jsonrpc": "2.0", "id": body["id"]!,
                "result": ["isError": true, "content": [["type": "text", "text": "boom"]]]]))
            default: return (202, [:], Data())
            }
        }
        let mcp = client(transport, MemoryCredentialStore(sampleCredentials()))
        await #expect(throws: GatewayError.tool("boom")) { _ = try await mcp.callTool("x", arguments: [:]) }
    }
}

final class GatewayStubState: @unchecked Sendable {
    private let lock = NSLock()
    private var unauthorized: Bool
    private var expiring: Bool
    private var calls = 0
    private(set) var session = ""
    private var sessions = 0

    init(unauthorizedOnce: Bool, expiring: Bool) {
        unauthorized = unauthorizedOnce
        self.expiring = expiring
    }

    func takeUnauthorized() -> Bool { lock.withLock { let u = unauthorized; unauthorized = false; return u } }
    func newSession() -> String { lock.withLock { sessions += 1; session = "session-\(sessions)"; return session } }
    /// Expires the session on the second tools/call only.
    func takeExpired() -> Bool {
        lock.withLock {
            calls += 1
            if expiring && calls == 2 { expiring = false; return true }
            return false
        }
    }
}
