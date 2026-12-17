import Foundation
import Testing
@testable import ArgoCore

private func method(_ request: URLRequest) -> String { bodyJSON(request)["method"] as? String ?? "" }

private func rpcResult(_ request: URLRequest, _ result: Any, headers: [String: String] = [:]) -> StubTransport.Reply {
    (200, headers.merging(["Content-Type": "application/json"]) { a, _ in a },
     json(["jsonrpc": "2.0", "id": bodyJSON(request)["id"]!, "result": result]))
}

@Suite struct MCPTests {
    @Test func sseParsing() {
        let data = Data("event: message\ndata: {\"a\":1}\n\nid: 2\ndata: {\"b\":\ndata: 2}\n\n".utf8)
        #expect(SSE.events(in: data) == ["{\"a\":1}", "{\"b\":\n2}"])
    }

    /// Stub gateway: initialize answers JSON with a session id, tools/call answers SSE.
    /// `droppedNotifications` answers that many `notifications/initialized` with 404.
    func gateway(expiring: Bool = false, unauthorizedOnce: Bool = false,
                 droppedNotifications: Int = 0) async throws -> (StubTransport, LoginVault) {
        let state = GatewayStubState(unauthorizedOnce: unauthorizedOnce, expiring: expiring,
                                     droppedNotifications: droppedNotifications)
        let transport = StubTransport { req in
            if req.url!.path == "/token" {
                return (200, [:], json(["access_token": "access-2", "expires_in": 3600]))
            }
            let body = bodyJSON(req)
            let auth = req.value(forHTTPHeaderField: "Authorization") ?? ""
            if state.takeUnauthorized(), auth == "Bearer access-1" {
                return (401, ["WWW-Authenticate": "Bearer error=\"invalid_token\""], Data())
            }
            switch body["method"] as? String ?? "" {
            case "initialize":
                return rpcResult(req, ["protocolVersion": "2025-06-18", "capabilities": [String: Any]()],
                                 headers: ["Mcp-Session-Id": state.newSession()])
            case "notifications/initialized":
                return state.takeDroppedNotification() ? (404, [:], Data()) : (202, [:], Data())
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
        return (transport, try await memoryVault(sampleCredentials()))
    }

    func client(_ transport: HTTPTransport, _ vault: LoginVault) -> MCPClient {
        MCPClient(endpoint: mcpURL, auth: OAuthClient(resource: mcpURL, transport: transport, vault: vault), transport: transport)
    }

    @Test func initializeThenCallWithSessionAndSSE() async throws {
        let (transport, store) = try await gateway()
        let mcp = client(transport, store)
        let text = try await mcp.callTool("portal_list_servers", arguments: [:])
        #expect(text == "hello world")
        #expect(transport.recorded.map(method) == ["initialize", "notifications/initialized", "tools/call"])
        let call = try #require(transport.recorded.last)
        #expect(call.value(forHTTPHeaderField: "Accept") == "application/json, text/event-stream")
        #expect(call.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2025-06-18")
        #expect(call.value(forHTTPHeaderField: "Authorization") == "Bearer access-1")
        _ = try await mcp.callTool("portal_list_servers", arguments: [:])
        #expect(transport.recorded.count == 4)
        #expect(transport.recorded.allSatisfy { $0.timeoutInterval == RequestTimeout.mcp })
    }

    @Test func initializeNamesArgoOnce() async throws {
        let (transport, store) = try await gateway()
        _ = try await client(transport, store).callTool("x", arguments: [:])
        let params = try #require(bodyJSON(transport.recorded[0])["params"] as? [String: Any])
        #expect((params["clientInfo"] as? [String: Any])?["name"] as? String == "argo")
        #expect(params["protocolVersion"] as? String == MCPClient.protocolVersion)
    }

    /// Two callers that start before the session is open share one `initialize`.
    @Test func concurrentFirstCallsSendOneInitialize() async throws {
        let entered = Gate(), release = Gate()
        let transport = AsyncStubTransport { req in
            switch method(req) {
            case "initialize":
                await entered.open()
                await release.wait()
                return rpcResult(req, ["protocolVersion": "2025-06-18"], headers: ["Mcp-Session-Id": "session-1"])
            case "notifications/initialized":
                return (202, [:], Data())
            default:
                guard req.value(forHTTPHeaderField: "Mcp-Session-Id") == "session-1" else { return (400, [:], Data()) }
                return rpcResult(req, ["content": [["type": "text", "text": "ok"]]])
            }
        }
        let mcp = client(transport, try await memoryVault(sampleCredentials()))
        let first = Task { try await mcp.callTool("a", arguments: [:]) }
        await entered.wait()
        let second = Task { try await mcp.callTool("b", arguments: [:]) }
        try await Task.sleep(for: .milliseconds(50))  // the second caller reaches the client while initialize waits
        await release.open()
        #expect(try await first.value == "ok")
        #expect(try await second.value == "ok")
        let methods = transport.recorded.map(method)
        #expect(methods.filter { $0 == "initialize" }.count == 1)
        #expect(methods.filter { $0 == "notifications/initialized" }.count == 1)
        #expect(methods.filter { $0 == "tools/call" }.count == 2)
    }

    @Test func refreshesOnceOn401() async throws {
        let (transport, store) = try await gateway(unauthorizedOnce: true)
        let text = try await client(transport, store).callTool("x", arguments: [:])
        #expect(text == "hello world")
        #expect(try await store.load(mcpURL)?.accessToken == "access-2")
        #expect(transport.recorded.contains { $0.url!.path == "/token" })
    }

    @Test func reinitializesWhenSessionExpires() async throws {
        let (transport, store) = try await gateway(expiring: true)
        let mcp = client(transport, store)
        _ = try await mcp.callTool("x", arguments: [:])
        let text = try await mcp.callTool("x", arguments: [:])
        #expect(text == "hello world")
        #expect(transport.recorded.map(method).filter { $0 == "initialize" }.count == 2)
    }

    /// The session drops between `initialize` and `notifications/initialized`: one fresh
    /// initialize, then the call goes through.
    @Test func a404OnInitializedReinitializes() async throws {
        let (transport, store) = try await gateway(droppedNotifications: 1)
        let text = try await client(transport, store).callTool("x", arguments: [:])
        #expect(text == "hello world")
        #expect(transport.recorded.map(method) == ["initialize", "notifications/initialized",
                                                   "initialize", "notifications/initialized", "tools/call"])
    }

    @Test func twoDropsDuringInitializeGiveUpWithAnHTTPError() async throws {
        let (transport, store) = try await gateway(droppedNotifications: 2)
        let mcp = client(transport, store)
        await #expect(throws: GatewayError.http(404, "session expired during initialize")) {
            _ = try await mcp.callTool("x", arguments: [:])
        }
        #expect(transport.recorded.map(method).filter { $0 == "initialize" }.count == 2)
        // The failed session is not kept: the next call opens a new one.
        _ = try await mcp.callTool("x", arguments: [:])
        #expect(transport.recorded.map(method).filter { $0 == "initialize" }.count == 3)
    }

    @Test func toolNamesSpanningTwoPagesAreAllFound() async throws {
        let transport = StubTransport { req in
            switch method(req) {
            case "initialize": return rpcResult(req, ["protocolVersion": "2025-06-18"])
            case "tools/list":
                let cursor = (bodyJSON(req)["params"] as? [String: Any])?["cursor"] as? String
                return cursor == "page-2"
                    ? rpcResult(req, ["tools": [["name": PortalTools.execute]]])
                    : rpcResult(req, ["tools": [["name": PortalTools.listServers]], "nextCursor": "page-2"])
            default: return (202, [:], Data())
            }
        }
        let names = try await client(transport, try await memoryVault(sampleCredentials())).listToolNames()
        #expect(names == [PortalTools.listServers, PortalTools.execute])
        #expect(PortalTools.offersCodeMode(names))
        #expect(transport.recorded.map(method).filter { $0 == "tools/list" }.count == 2)
    }

    @Test func aCursorThatNeverEndsStopsAtThePageCap() async throws {
        let transport = StubTransport { req in
            switch method(req) {
            case "initialize": return rpcResult(req, [String: Any]())
            case "tools/list": return rpcResult(req, ["tools": [["name": "t"]], "nextCursor": "again"])
            default: return (202, [:], Data())
            }
        }
        let names = try await client(transport, try await memoryVault(sampleCredentials())).listToolNames()
        #expect(names.count == MCPClient.maxToolPages)
    }

    @Test func toolErrorThrows() async throws {
        let transport = StubTransport { req in
            switch method(req) {
            case "initialize": return rpcResult(req, [String: Any]())
            case "tools/call": return rpcResult(req, ["isError": true, "content": [["type": "text", "text": "boom"]]])
            default: return (202, [:], Data())
            }
        }
        let mcp = client(transport, try await memoryVault(sampleCredentials()))
        await #expect(throws: GatewayError.tool("boom")) { _ = try await mcp.callTool("x", arguments: [:]) }
    }

    /// The fresh session dies at once too: the call fails, and the next one opens a new session
    /// instead of sending the dead id again.
    @Test func aSecondExpiryForgetsTheSession() async throws {
        let calls = Visits()
        let transport = StubTransport { req in
            switch method(req) {
            case "initialize": return rpcResult(req, ["protocolVersion": "2025-06-18"], headers: ["Mcp-Session-Id": UUID().uuidString])
            case "tools/call":
                calls.add((0, ""))
                return calls.all.count <= 2 ? (404, [:], Data())
                    : rpcResult(req, ["content": [["type": "text", "text": "ok"]]])
            default: return (202, [:], Data())
            }
        }
        let mcp = client(transport, try await memoryVault(sampleCredentials()))
        await #expect(throws: GatewayError.http(404, "session expired again")) { _ = try await mcp.callTool("x", arguments: [:]) }
        #expect(try await mcp.callTool("x", arguments: [:]) == "ok")
        #expect(transport.recorded.map(method).filter { $0 != "notifications/initialized" }
            == ["initialize", "tools/call", "initialize", "tools/call", "initialize", "tools/call"])
    }

    /// A server's text can echo the request, bearer token included: only `detail` shows it.
    @Test func errorTextLeavesServerBodiesOut() {
        let errors: [GatewayError] = [.http(400, "Authorization: Bearer secret-1"), .rpc(-1, "Bearer secret-1"),
                                      .tool("Bearer secret-1")]
        for error in errors {
            #expect(!error.description.contains("secret-1"), "\(error)")
            #expect(error.detail.contains("secret-1"))
        }
        #expect(GatewayError.http(502, "").detail == "HTTP 502")
    }

    /// `initialize` names the version the app bundle carries.
    @Test func clientVersionMatchesTheBundle() throws {
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Info.plist")
        let info = try #require(NSDictionary(contentsOf: plist))
        #expect(info["CFBundleShortVersionString"] as? String == MCPClient.clientVersion)
    }
}

final class GatewayStubState: @unchecked Sendable {
    private let lock = NSLock()
    private var unauthorized: Bool
    private var expiring: Bool
    private var droppedNotifications: Int
    private var calls = 0
    private(set) var session = ""
    private var sessions = 0

    init(unauthorizedOnce: Bool, expiring: Bool, droppedNotifications: Int = 0) {
        unauthorized = unauthorizedOnce
        self.expiring = expiring
        self.droppedNotifications = droppedNotifications
    }

    func takeUnauthorized() -> Bool { lock.withLock { let u = unauthorized; unauthorized = false; return u } }
    func newSession() -> String { lock.withLock { sessions += 1; session = "session-\(sessions)"; return session } }
    func takeDroppedNotification() -> Bool {
        lock.withLock {
            guard droppedNotifications > 0 else { return false }
            droppedNotifications -= 1
            return true
        }
    }
    /// Expires the session on the second tools/call only.
    func takeExpired() -> Bool {
        lock.withLock {
            calls += 1
            if expiring && calls == 2 { expiring = false; return true }
            return false
        }
    }
}
