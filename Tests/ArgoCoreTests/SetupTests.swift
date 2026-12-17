import Foundation
import Testing
@testable import ArgoCore

private func tempURL(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("argo-test-\(UUID().uuidString)/\(name)")
}

@MainActor @Suite struct SetupFlowTests {
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ s: String) { lock.withLock { lines.append(s) } }
        var all: [String] { lock.withLock { lines } }
    }

    func backend(_ log: Log, check: AddressCheckResult = .ok(mcpURL), signIn: Error? = nil,
                 slack: SlackAccessResult = .ready) -> SetupBackend {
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

    @Test func opensWithAProblemAlreadyShown() {
        let flow = SetupFlow(backend: backend(Log()), connections: ConnectionFile(url: tempURL("connection.json")),
                             problem: .failed("Argo can't read its saved connection."))
        #expect(flow.snapshot.stage == .connect)
        #expect(flow.snapshot.problem == .failed("Argo can't read its saved connection."))
    }

    @Test func walksFromAddressToResult() async throws {
        let log = Log()
        let connections = ConnectionFile(url: tempURL("connection.json"))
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
        #expect(try connected == .companyGateway(mcpURL) && connections.load() == connected)
        #expect(flow.snapshot.signedInAs == "Ada Quill")
    }

    @Test func failuresKeepTheAddressAndSayWhat() async throws {
        let log = Log()
        let connections = ConnectionFile(url: tempURL("connection.json"))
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
        #expect(try connections.load() == nil)  // nothing saved until Slack answers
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
