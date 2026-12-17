import Foundation
import Testing
@testable import ArgoCore

private struct OfflineTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.cannotFindHost) }
}

private func tempURL(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("argo-test-\(UUID().uuidString)/\(name)")
}

/// A gateway that answers like the code-mode portal: 401 to strangers, OAuth metadata, tools.
private func portalStub(path: String = "/mcp", tools: [String] = ["portal_list_servers", "portal_codemode_execute"],
                        servers: String = serverListEnabled, toggleReply: String = "done") -> StubTransport {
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
            let ok = { (result: Any) in (200, ["Content-Type": "application/json"], json(["jsonrpc": "2.0", "id": id, "result": result])) }
            switch body["method"] as? String {
            case "initialize": return ok(["protocolVersion": "2025-06-18"])
            case "tools/list": return ok(["tools": tools.map { ["name": $0] }])
            case "tools/call":
                let name = (body["params"] as? [String: Any])?["name"] as? String
                let text = name == "portal_list_servers" ? servers : toggleReply
                return ok(["content": [["type": "text", "text": text]]])
            default: return (202, [:], Data())
            }
        default:
            return (404, [:], Data())
        }
    }
}

@Suite struct ConnectionTests {
    @Test func addressFieldAcceptsHostsAndFullAddresses() {
        #expect(GatewayAddress.parse("mcp.example.com")?.absoluteString == "https://mcp.example.com")
        #expect(GatewayAddress.parse("  https://MCP.example.com/mcp \n")?.absoluteString == "https://mcp.example.com/mcp")
        #expect(GatewayAddress.parse("not an address") == nil)
        #expect(GatewayAddress.parse("ftp://mcp.example.com") == nil)
        #expect(GatewayAddress.parse("intranet") == nil)
    }

    @Test func oldLoginBecomesTheSavedGateway() throws {
        let store = ConnectionStore(url: tempURL("connection.json"))
        defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
        #expect(store.loadOrMigrate { nil } == nil)
        let migrated = store.loadOrMigrate { sampleCredentials() }
        #expect(migrated == .companyGateway(URL(string: "https://gw.example/mcp")!))
        #expect(store.load() == migrated)
    }

    @Test func unfinishedSetupLoginIsNotMigrated() {
        var creds = sampleCredentials()
        creds.resource = URL(string: "https://other.example/mcp")!
        #expect(ConnectionStore.legacyEndpoint(creds) == nil)
    }

    @Test func checkFindsAnMCPServerAndItsSignIn() async {
        #expect(await Gateway.check(mcpURL, transport: portalStub()) == .ok(mcpURL))
        // A bare host also tries /mcp.
        #expect(await Gateway.check(URL(string: "https://gw.example")!, transport: portalStub()) == .ok(mcpURL))
    }

    @Test func checkTellsWrongFromUnreachable() async {
        let web = StubTransport { _ in (200, ["Content-Type": "text/html"], Data("<html>".utf8)) }
        #expect(await Gateway.check(mcpURL, transport: web) == .notMCP)
        #expect(await Gateway.check(mcpURL, transport: OfflineTransport()) == .unreachable)
        // 401 but no OAuth metadata: not a server Argo can sign in to.
        let bare = StubTransport { req in req.url!.path == "/mcp" ? (401, ["WWW-Authenticate": "Bearer"], Data()) : (404, [:], Data()) }
        #expect(await Gateway.check(mcpURL, transport: bare) == .notMCP)
    }

    @Test func confirmSlackReadsToolsAndServers() async throws {
        func gateway(_ t: StubTransport) -> Gateway {
            Gateway(endpoint: mcpURL, store: MemoryCredentialStore(sampleCredentials()), transport: t)
        }
        #expect(try await gateway(portalStub()).confirmSlack() == .ready)
        #expect(try await gateway(portalStub(tools: ["search"])).confirmSlack() == .noSlack)
        #expect(try await gateway(portalStub(servers: "- Linear MCP (linear-mcp-server): ✓ enabled")).confirmSlack() == .noSlack)
        let off = portalStub(servers: "- Slack MCP (slack-mcp): disabled", toggleReply: "Authorize at https://slack.example/approve")
        #expect(try await gateway(off).confirmSlack() == .needsApproval(URL(string: "https://slack.example/approve")!))
    }
}

@MainActor @Suite struct SetupFlowTests {
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ s: String) { lock.withLock { lines.append(s) } }
        var all: [String] { lock.withLock { lines } }
    }

    func backend(_ log: Log, check: AddressCheck = .ok(mcpURL), signIn: Error? = nil,
                 slack: SlackAccess = .ready) -> SetupBackend {
        SetupBackend(
            check: { _ in log.add("check"); return check },
            signIn: { _, beforeSave in
                log.add("browser")
                if let signIn { throw signIn }
                await beforeSave()
                log.add("saved")
            },
            confirmSlack: { _ in log.add("slack"); return slack },
            slackAnswers: { _ in log.add("answers"); return true },
            whoami: { _ in "Ada Quill" },
            openURL: { log.add("open \($0.host ?? "")") })
    }

    func waitFor(_ flow: SetupFlow, _ stage: SetupFlow.Stage) async {
        for _ in 0..<300 where flow.snapshot.stage != stage { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func walksFromAddressToResult() async throws {
        let log = Log()
        let connections = ConnectionStore(url: tempURL("connection.json"))
        defer { try? FileManager.default.removeItem(at: connections.url.deletingLastPathComponent()) }
        let flow = SetupFlow(backend: backend(log, slack: .needsApproval(URL(string: "https://slack.example/ok")!)),
                             connections: connections)
        flow.keychainPause = .zero
        flow.approvalInterval = .milliseconds(1)
        flow.setAddress("gw.example/mcp")
        var stages: [SetupFlow.Stage] = []
        flow.onChange = { if stages.last != flow.snapshot.stage { stages.append(flow.snapshot.stage) } }
        var connected: Connection?
        flow.onConnected = { connected = $0 }
        flow.submit()
        await waitFor(flow, .found)
        #expect(stages.drop { $0 == .connect } == [.checking, .browser, .saving, .slack, .approval, .found])
        #expect(log.all == ["check", "browser", "saved", "slack", "open slack.example", "answers"])
        #expect(connected == .companyGateway(mcpURL) && connections.load() == connected)
        #expect(flow.snapshot.signedInAs == "Ada Quill")
    }

    @Test func failuresKeepTheAddressAndSayWhat() async {
        let log = Log()
        let connections = ConnectionStore(url: tempURL("connection.json"))
        let bad = SetupFlow(backend: backend(log, check: .unreachable), connections: connections)
        bad.setAddress("https://typo.example/mcp")
        bad.submit()
        await waitFor(bad, .connect)
        #expect(bad.snapshot.problem == .unreachable(host: "typo.example"))
        #expect(bad.snapshot.address == "https://typo.example/mcp")

        let invalid = SetupFlow(backend: backend(log), connections: connections)
        invalid.setAddress("two words")
        invalid.submit()
        #expect(invalid.snapshot.problem == .invalid && invalid.snapshot.stage == .connect)

        let closed = SetupFlow(backend: backend(log, signIn: GatewayError.signInTimedOut), connections: connections)
        closed.setAddress("gw.example")
        closed.submit()
        await waitFor(closed, .timedOut)
        #expect(closed.snapshot.stage == .timedOut)

        let noSlack = SetupFlow(backend: backend(log, slack: .noSlack), connections: connections)
        noSlack.keychainPause = .zero
        noSlack.setAddress("gw.example")
        noSlack.submit()
        await waitFor(noSlack, .noSlack)
        #expect(noSlack.snapshot.stage == .noSlack)
        #expect(connections.load() == nil)  // nothing saved until Slack answers
    }

    @Test func signOutNeverOpensTheBrowserByItself() async throws {
        let logins = Counter()
        let url = tempURL("state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let source = LiveSource(endpoint: testEndpoint, fetcher: StubFetcher(), stateFile: StateFile(url: url), signedIn: true,
                                whoami: { ("U1", "Ada Quill") }, login: { logins.bump() },
                                openURL: { _ in }, autoSignIn: true)
        await source.signOut()
        source.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(source.status == .signedOut && source.canSignIn && logins.value == 0)
    }
}
