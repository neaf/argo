import Foundation
import Network
import Testing
@testable import ArgoCore

let mcpURL = URL(string: "https://gw.example/mcp")!

/// What the stub browser got back from the loopback listener, in order.
final class Visits: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [(status: Int, body: String)] = []
    func add(_ v: (Int, String)) { lock.withLock { list.append(v) } }
    var all: [(status: Int, body: String)] { lock.withLock { list } }
    var statuses: [Int] { all.map(\.status) }
}

/// One GET to the loopback listener, as the browser would send it.
func visit(_ url: URL) async -> (Int, String) {
    guard let (data, response) = try? await URLSession.shared.data(from: url) else { return (0, "") }
    return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
}

/// The authorize URL's `redirect_uri` and `state`.
func redirectParts(_ authorize: URL) -> (redirect: String, state: String) {
    let q = Dictionary(uniqueKeysWithValues: URLComponents(url: authorize, resolvingAgainstBaseURL: false)!
        .queryItems!.map { ($0.name, $0.value ?? "") })
    return (q["redirect_uri"]!, q["state"]!)
}

/// A gateway's OAuth endpoints: registration, then a code exchange for `code-123`.
func signInStub() -> StubTransport {
    StubTransport { req in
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
}

/// A browser that completes the sign-in with `code-123`.
let approvingBrowser: @Sendable (URL) -> Void = { url in
    let (redirect, state) = redirectParts(url)
    Task { _ = await visit(URL(string: "\(redirect)?code=code-123&state=\(state)")!) }
}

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
        let meta = try await OAuthClient(resource: mcpURL, transport: transport, vault: memoryVault()).discover()
        #expect(meta.tokenEndpoint.absoluteString == "https://gw.example/token")
        #expect(meta.registrationEndpoint?.absoluteString == "https://gw.example/register")
        #expect(transport.recorded.allSatisfy { $0.timeoutInterval == RequestTimeout.oauth })
    }

    @Test func discoveryFallsBackToDefaultPaths() async throws {
        let transport = StubTransport { _ in (404, [:], Data()) }
        let meta = try await OAuthClient(resource: mcpURL, transport: transport, vault: memoryVault()).discover()
        #expect(meta.authorizationEndpoint.absoluteString == "https://gw.example/authorize")
    }

    /// Full login against a stub server; the "browser" follows the redirect to the real loopback listener.
    @Test func loginRegistersAuthorizesAndStoresTokens() async throws {
        let transport = signInStub()
        let vault = try await memoryVault()
        let client = OAuthClient(resource: mcpURL, transport: transport, vault: vault)
        let opened = OpenedURL()
        let creds = try await client.login { url in
            opened.set(url)
            approvingBrowser(url)
        }
        #expect(creds.accessToken == "at-1")
        #expect(try await vault.load(mcpURL)?.refreshToken == "rt-1")
        #expect(try await vault.load(mcpURL)?.clientId == "client-xyz")
        #expect(try await vault.load(mcpURL)?.resource == mcpURL)
        let q = URLComponents(url: try #require(opened.value), resolvingAgainstBaseURL: false)!.queryItems!
        #expect(q.contains(URLQueryItem(name: "code_challenge_method", value: "S256")))
        #expect(q.contains(URLQueryItem(name: "response_type", value: "code")))
        #expect(q.contains(URLQueryItem(name: "resource", value: mcpURL.absoluteString)))
        #expect(transport.recorded.allSatisfy { $0.timeoutInterval == RequestTimeout.oauth })
    }

    /// Requests without the sign-in's `state`, or without a code or error, get 404 and leave the
    /// wait open; the real redirect after them still signs in.
    @Test func strayCallbacksGet404AndTheRealRedirectCompletes() async throws {
        let vault = try await memoryVault()
        let visits = Visits()
        try await OAuthClient(resource: mcpURL, transport: signInStub(), vault: vault).login { url in
            let (redirect, state) = redirectParts(url)
            Task {
                for target in ["\(redirect)?code=code-123", "\(redirect)?code=code-123&state=wrong",
                               "\(redirect)?state=\(state)", redirect.replacingOccurrences(of: "/callback", with: "/favicon.ico"),
                               "\(redirect)?code=code-123&state=\(state)"] {
                    visits.add(await visit(URL(string: target)!))
                }
            }
        }
        for _ in 0..<200 where visits.all.count < 5 { try await Task.sleep(for: .milliseconds(10)) }  // the page lands after login returns
        #expect(visits.statuses == [404, 404, 404, 404, 200])
        #expect(visits.all.last?.body.contains("Argo is signed in.") == true)
        #expect(try await vault.load(mcpURL)?.accessToken == "at-1")
    }

    @Test func errorRedirectShowsAFailurePage() async throws {
        let vault = try await memoryVault()
        let visits = Visits()
        let client = OAuthClient(resource: mcpURL, transport: signInStub(), vault: vault)
        await #expect(throws: GatewayError.self) {
            try await client.login { url in
                let (redirect, state) = redirectParts(url)
                Task { visits.add(await visit(URL(string: "\(redirect)?error=access_denied&state=\(state)")!)) }
            }
        }
        for _ in 0..<200 where visits.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }  // the page lands after login returns
        #expect(visits.statuses == [200])
        #expect(visits.all.first?.body.contains("Argo is not signed in.") == true)
        #expect(visits.all.first?.body.contains("Argo is signed in.") == false)
        #expect(try await vault.load(mcpURL) == nil)
    }

    /// Cancel while setup shows its Keychain line: the earlier login for this endpoint stays as it was.
    @Test func cancelDuringBeforeSaveWritesNothing() async throws {
        let earlier = sampleCredentials(access: "earlier")
        let vault = try await memoryVault(earlier)
        let client = OAuthClient(resource: mcpURL, transport: signInStub(), vault: vault)
        // Its own task: `beforeSave` cancels the task that runs the login.
        let login = Task {
            try await client.login(openBrowser: approvingBrowser, beforeSave: { withUnsafeCurrentTask { $0?.cancel() } })
        }
        await #expect(throws: CancellationError.self) { try await login.value }
        #expect(try await vault.load(mcpURL) == earlier)
    }

    @Test func signOutDuringSignInWritesNothing() async throws {
        let vault = try await memoryVault()
        let client = OAuthClient(resource: mcpURL, transport: signInStub(), vault: vault)
        await #expect(throws: CancellationError.self) {
            try await client.login(openBrowser: approvingBrowser, beforeSave: { try? await vault.delete(mcpURL) })
        }
        #expect(try await vault.load(mcpURL) == nil)
    }

    @Test func timeoutEndsLogin() async throws {
        let client = OAuthClient(resource: mcpURL, transport: signInStub(), vault: try await memoryVault())
        let start = ContinuousClock.now
        await #expect(throws: GatewayError.signInTimedOut) {
            try await client.login(openBrowser: { _ in }, timeout: 0.2)
        }
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func cancelEndsLogin() async throws {
        let vault = try await memoryVault()
        let client = OAuthClient(resource: mcpURL, transport: signInStub(), vault: vault)
        let opened = Gate()
        let task = Task { try await client.login(openBrowser: { _ in Task { await opened.open() } }) }
        await opened.wait()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await vault.load(mcpURL) == nil)
    }

    /// A login stored for gateway B is "signed out" at gateway A, and nothing reaches A with it.
    @Test func anotherEndpointsLoginIsNeverSent() async throws {
        let other = URL(string: "https://gw-b.example/mcp")!
        let vault = try await memoryVault(sampleCredentials(access: "token-b", resource: other))
        let transport = StubTransport { _ in (200, ["Content-Type": "application/json"], json(["jsonrpc": "2.0", "id": 1, "result": [:]])) }
        let auth = OAuthClient(resource: mcpURL, transport: transport, vault: vault)
        await #expect(throws: GatewayError.signedOut) { _ = try await auth.accessToken() }
        let mcp = MCPClient(endpoint: mcpURL, auth: auth, transport: transport)
        await #expect(throws: GatewayError.signedOut) { _ = try await mcp.callTool("x", arguments: [:]) }
        #expect(transport.recorded.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        #expect(try await vault.load(other)?.accessToken == "token-b")
    }

    @Test func refreshKeepsOldRefreshTokenWhenNotRotated() async throws {
        let vault = try await memoryVault(sampleCredentials())
        let transport = StubTransport { req in
            formBody(req)["grant_type"] == "refresh_token" && formBody(req)["refresh_token"] == "refresh-1"
                ? (200, [:], json(["access_token": "access-2", "expires_in": 60]))
                : (400, [:], json(["error": "invalid_request"]))
        }
        let client = OAuthClient(resource: mcpURL, transport: transport, vault: vault)
        try await client.refresh()
        #expect(try await vault.load(mcpURL)?.accessToken == "access-2")
        #expect(try await vault.load(mcpURL)?.refreshToken == "refresh-1")
        #expect(transport.recorded.allSatisfy { $0.timeoutInterval == RequestTimeout.oauth })
    }

    @Test func expiredTokenRefreshesBeforeUse() async throws {
        let vault = try await memoryVault(sampleCredentials(expiresAt: Date().addingTimeInterval(10)))
        let transport = StubTransport { _ in (200, [:], json(["access_token": "fresh", "refresh_token": "r2", "expires_in": 3600])) }
        let token = try await OAuthClient(resource: mcpURL, transport: transport, vault: vault).accessToken()
        #expect(token == "fresh")
        #expect(try await vault.load(mcpURL)?.refreshToken == "r2")
    }

    @Test(arguments: ["invalid_grant", "invalid_client"]) func oauthErrorSignsOut(error: String) async throws {
        let vault = try await memoryVault(sampleCredentials())
        let transport = StubTransport { _ in (400, [:], json(["error": error])) }
        let client = OAuthClient(resource: mcpURL, transport: transport, vault: vault)
        await #expect(throws: GatewayError.signedOut) { try await client.refresh() }
        #expect(try await vault.load(mcpURL) == nil)
    }

    /// A bare 401 from the token endpoint (a proxy, an outage) is transient: the login stays.
    @Test func http401FromTokenEndpointKeepsTheLogin() async throws {
        let login = sampleCredentials()
        let vault = try await memoryVault(login)
        let client = OAuthClient(resource: mcpURL, transport: StubTransport { _ in (401, [:], Data()) }, vault: vault)
        await #expect(throws: GatewayError.oauth("token request failed: HTTP 401")) { try await client.refresh() }
        #expect(try await vault.load(mcpURL) == login)
    }

    @Test func signOutDuringASlowRefreshLeavesNoLogin() async throws {
        let vault = try await memoryVault(sampleCredentials())
        let entered = Gate(), release = Gate()
        let transport = AsyncStubTransport { _ in
            await entered.open()
            await release.wait()
            return (200, [:], json(["access_token": "access-2", "refresh_token": "refresh-2", "expires_in": 3600]))
        }
        let client = OAuthClient(resource: mcpURL, transport: transport, vault: vault)
        let refresh = Task { try await client.refresh() }
        await entered.wait()
        try await client.signOut()
        await release.open()
        await #expect(throws: GatewayError.signedOut) { try await refresh.value }
        #expect(try await vault.load(mcpURL) == nil)
    }

    @Test func noCredentialsIsSignedOut() async throws {
        let client = OAuthClient(resource: mcpURL, transport: StubTransport { _ in (500, [:], Data()) }, vault: try await memoryVault())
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
    @Test func returnsTheCodeOnlyWithTheExpectedState() async throws {
        let server = LoopbackServer(state: "s")
        let port = try await server.start()
        defer { server.stop() }
        #expect(port > 0)
        let base = "http://127.0.0.1:\(port)"
        #expect(await visit(URL(string: "\(base)/favicon.ico")!).0 == 404)
        #expect(await visit(URL(string: "\(base)/callback?code=a%20b")!).0 == 404)
        let (status, body) = await visit(URL(string: "\(base)/callback?code=a%20b&state=s")!)
        #expect(status == 200 && body.contains("Argo is signed in."))
        #expect(try await server.waitForCallback(timeout: 5) == .code("a b"))
        #expect(await visit(URL(string: "\(base)/callback?code=c&state=s")!).0 == 404)  // one shot
    }

    /// A cancel that lands before the wait stored its continuation still ends the wait.
    @Test func cancelBeforeTheWaitStartsEndsIt() async throws {
        for _ in 0..<20 {
            let server = LoopbackServer(state: "s")
            _ = try await server.start()
            let wait = Task { try await server.waitForCallback(timeout: 30) }
            wait.cancel()
            await #expect(throws: CancellationError.self) { _ = try await wait.value }
            server.stop()
        }
    }

    /// A browser may send the request line in more than one packet.
    @Test func aRequestLineInPiecesStillCounts() async throws {
        let server = LoopbackServer(state: "s")
        let port = try await server.start()
        defer { server.stop() }
        let connection = NWConnection(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: port)), using: .tcp)
        connection.start(queue: .global())
        defer { connection.cancel() }
        for piece in ["GET /callback?co", "de=x&state=s HTTP/1.1\r\n", "Host: 127.0.0.1\r\n\r\n"] {
            connection.send(content: Data(piece.utf8), completion: .idempotent)
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try await server.waitForCallback(timeout: 5) == .code("x"))
    }

    @Test func startAfterStopEnds() async {
        let server = LoopbackServer(state: "s")
        server.stop()
        await #expect(throws: CancellationError.self) { _ = try await server.start() }
    }
}

private struct OfflineTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.cannotFindHost) }
}

/// Answers the MCP endpoint itself, then loses the network for every other request.
private struct DroppingTransport: HTTPTransport {
    let answer: StubTransport
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard request.url?.path == "/mcp" else { throw URLError(.networkConnectionLost) }
        return try await answer.send(request)
    }
}

/// A gateway that answers like the code-mode portal: 401 to strangers, OAuth metadata, tools.
/// `toolsPerPage` splits `tools/list` into pages of that many names.
private func portalStub(path: String = "/mcp", tools: [String] = [PortalTools.listServers, PortalTools.execute],
                        toolsPerPage: Int = 100, servers: String = serverListEnabled,
                        toggleReply: String = "done") -> StubTransport {
    StubTransport { req in
        switch req.url!.path {
        case "/.well-known/oauth-protected-resource\(path)":
            return (200, [:], json(["authorization_servers": ["https://gw.example"]]))
        case "/.well-known/oauth-authorization-server":
            return (200, [:], json(["authorization_endpoint": "https://gw.example/authorize",
                                    "token_endpoint": "https://gw.example/token",
                                    "registration_endpoint": "https://gw.example/register"]))
        case path:
            guard req.value(forHTTPHeaderField: "Authorization") != nil else {
                return (401, ["WWW-Authenticate": "Bearer realm=\"OAuth\""], Data())
            }
            let body = bodyJSON(req)
            let id = body["id"] ?? 0
            let params = body["params"] as? [String: Any]
            let ok = { (result: Any) in (200, ["Content-Type": "application/json"], json(["jsonrpc": "2.0", "id": id, "result": result])) }
            switch body["method"] as? String {
            case "initialize": return ok(["protocolVersion": "2025-06-18"])
            case "tools/list":
                let start = Int(params?["cursor"] as? String ?? "") ?? 0
                let page = tools.dropFirst(start).prefix(toolsPerPage)
                var result: [String: Any] = ["tools": page.map { ["name": $0] }]
                if start + toolsPerPage < tools.count { result["nextCursor"] = String(start + toolsPerPage) }
                return ok(result)
            case "tools/call":
                let text = params?["name"] as? String == PortalTools.listServers ? servers : toggleReply
                return ok(["content": [["type": "text", "text": text]]])
            default: return (202, [:], Data())
            }
        default:
            return (404, [:], Data())
        }
    }
}

private func toolCalls(_ transport: StubTransport) -> [String] {
    transport.recorded.compactMap { (bodyJSON($0)["params"] as? [String: Any])?["name"] as? String }
}

@Suite struct AddressTests {
    @Test func addressFieldAcceptsHostsAndFullAddresses() {
        #expect(GatewayAddress.parse("mcp.example.com")?.absoluteString == "https://mcp.example.com")
        #expect(GatewayAddress.parse("  https://MCP.example.com/mcp#top \n")?.absoluteString == "https://mcp.example.com/mcp")
        #expect(GatewayAddress.parse("not an address") == nil)
        #expect(GatewayAddress.parse("ftp://mcp.example.com") == nil)
        #expect(GatewayAddress.parse("intranet") == nil)
    }

    /// Plain http would send the bearer token in clear text, so only `localhost` may use it.
    @Test func plainHTTPOnlyForLocalhost() {
        #expect(GatewayAddress.parse("http://gw.example") == nil)
        #expect(GatewayAddress.parse("http://gw.example/mcp") == nil)
        #expect(GatewayAddress.parse("HTTP://127.0.0.1:8080/mcp") == nil)
        #expect(GatewayAddress.parse("http://localhost:8080/mcp")?.absoluteString == "http://localhost:8080/mcp")
        #expect(GatewayAddress.parse("HTTP://LocalHost:8080/mcp")?.absoluteString == "http://localhost:8080/mcp")
        #expect(GatewayAddress.parse("localhost:8080/mcp")?.absoluteString == "https://localhost:8080/mcp")
    }

    /// A user or password part is a secret that would be saved and shown.
    @Test func userAndPasswordPartsAreRejected() {
        #expect(GatewayAddress.parse("https://user:pw@gw.example") == nil)
        #expect(GatewayAddress.parse("https://user@gw.example/mcp") == nil)
        #expect(GatewayAddress.parse("user:pw@gw.example") == nil)
        #expect(GatewayAddress.parse("http://user:pw@localhost/mcp") == nil)
    }

    @Test func checkFindsAnMCPServerAndItsSignIn() async {
        #expect(await AddressCheck.check(mcpURL, transport: portalStub()) == .ok(mcpURL))
        // A bare host also tries /mcp.
        #expect(await AddressCheck.check(URL(string: "https://gw.example")!, transport: portalStub()) == .ok(mcpURL))
    }

    @Test func checkTellsWrongFromUnreachable() async {
        let web = StubTransport { _ in (200, ["Content-Type": "text/html"], Data("<html>".utf8)) }
        #expect(await AddressCheck.check(mcpURL, transport: web) == .notMCP)
        #expect(await AddressCheck.check(mcpURL, transport: OfflineTransport()) == .unreachable)
        // 401 but no OAuth metadata: not a server Argo can sign in to.
        let bare = StubTransport { req in req.url!.path == "/mcp" ? (401, ["WWW-Authenticate": "Bearer"], Data()) : (404, [:], Data()) }
        #expect(await AddressCheck.check(mcpURL, transport: bare) == .notMCP)
    }

    /// The network drops after the 401 answer: no answer is "unreachable", not "not a gateway".
    @Test func aDropAfterTheChallengeIsUnreachable() async {
        let dropping = DroppingTransport(answer: portalStub())
        #expect(await AddressCheck.check(mcpURL, transport: dropping) == .unreachable)
    }

    @Test func checkRequestsCarryTheirTimeouts() async throws {
        let transport = portalStub()
        _ = await AddressCheck.check(mcpURL, transport: transport)
        let probe = try #require(transport.recorded.first)
        #expect(probe.httpMethod == "POST" && probe.timeoutInterval == RequestTimeout.addressCheck)
        #expect(probe.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(transport.recorded.dropFirst().allSatisfy { $0.timeoutInterval == RequestTimeout.oauth })
        let params = try #require(bodyJSON(probe)["params"] as? [String: Any])
        #expect((params["clientInfo"] as? [String: Any])?["name"] as? String == "argo")
    }
}

@Suite struct PortalTests {
    func gateway(_ t: StubTransport) async throws -> Gateway {
        Gateway(endpoint: mcpURL, vault: try await memoryVault(sampleCredentials()), transport: t)
    }

    func confirm(_ t: StubTransport) async throws -> SlackAccessResult {
        try await SlackAccess.confirm(try await gateway(t).mcp)
    }

    @Test func confirmSlackReadsToolsAndServers() async throws {
        #expect(try await confirm(portalStub()) == .ready)
        #expect(try await confirm(portalStub(tools: ["search"])) == .noSlack)
        #expect(try await confirm(portalStub(servers: "- Linear MCP (linear-mcp-server): ✓ enabled")) == .noSlack)
        let off = portalStub(servers: "- Slack MCP (slack-mcp): disabled", toggleReply: "Authorize at https://slack.example/approve")
        #expect(try await confirm(off) == .needsApproval(URL(string: "https://slack.example/approve")!))
    }

    /// The portal tools on separate `tools/list` pages still count as a code-mode portal.
    @Test func confirmSlackReadsEveryToolsPage() async throws {
        let paged = portalStub(tools: ["search", PortalTools.listServers, "other", PortalTools.execute], toolsPerPage: 2)
        #expect(try await confirm(paged) == .ready)
        #expect(paged.recorded.filter { bodyJSON($0)["method"] as? String == "tools/list" }.count == 2)
    }

    /// A Slack server that is off is toggled once, never twice (the tool toggles, not sets). A reply
    /// without a link is checked by reading the list again; this stub's list still says off.
    @Test func confirmSlackTogglesOnce() async throws {
        let off = portalStub(servers: "- Slack MCP (slack-mcp): ✗ disabled", toggleReply: "Server slack-mcp enabled.")
        #expect(try await confirm(off) == .noSlack)
        #expect(toolCalls(off) == [PortalTools.listServers, PortalTools.toggleServer, PortalTools.listServers])
        let toggle = try #require(off.recorded.compactMap { bodyJSON($0)["params"] as? [String: Any] }
            .first { $0["name"] as? String == PortalTools.toggleServer })
        #expect(toggle["arguments"] as? [String: String] == ["server_id": "slack-mcp", "action": "toggle"])
    }

    @Test func serverListLines() {
        #expect(PortalTools.serverState("slack-mcp", in: serverListEnabled) == .enabled)
        #expect(PortalTools.serverState("slack-mcp", in: "- Slack MCP (slack-mcp): ✗ disabled") == .disabled)
        #expect(PortalTools.serverState("slack-mcp", in: "- Slack MCP (slack-mcp): enabled") == .enabled)
        #expect(PortalTools.serverState("slack-mcp", in: "- Linear MCP (linear-mcp-server): ✓ enabled") == nil)
        #expect(PortalTools.consentLink(in: "Open (https://slack.example/ok?state=1) to approve")?.absoluteString
                == "https://slack.example/ok?state=1")
        #expect(PortalTools.consentLink(in: "Server slack-mcp enabled.") == nil)
    }
}
