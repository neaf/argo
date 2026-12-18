import ArgoCore
import Foundation

/// `--fake setup` and Change Connection… in `--fake` runs: setup's states with scripted answers,
/// no network, no keychain, no browser. The address picks the path: "typo" can't be reached,
/// "notmcp" is not an MCP server, "closed" times out in the browser, "noslack" has no Slack;
/// anything else asks for Slack's approval once, then works. Claude Code's config "holds"
/// `found` (`--fake setup none`: nothing). Another address than the fake list's, while it has
/// rows, reaches the confirm step.
struct FakeSetup: SetupBackend {
    static let found = ["https://mcp-gateway.northwind.example/mcp", "https://tools.contoso.example/mcp"]
        .compactMap(URL.init(string:))
    /// The gateway the `--fake` list runs on.
    static let listEndpoint = URL(string: "https://mcp-gateway.example.com/mcp")!

    var found: [URL] = FakeSetup.found
    private let approvals = Counter()

    func check(_ url: URL) async -> AddressCheckResult {
        try? await Task.sleep(for: .seconds(1))
        let host = url.host ?? ""
        if host.contains("typo") { return .unreachable }
        if host.contains("notmcp") { return .notMCP }
        return .ok(url.path.isEmpty || url.path == "/" ? url.appendingPathComponent("mcp") : url)
    }

    func signIn(_ endpoint: URL, beforeSave: @escaping @Sendable () async -> Void) async throws {
        try await Task.sleep(for: .seconds(2.5))
        if endpoint.host?.contains("closed") == true { throw GatewayError.signInTimedOut }
        await beforeSave()
    }

    func slackAccess(_ endpoint: URL) async throws -> SlackAccessResult {
        try await Task.sleep(for: .seconds(1))
        if endpoint.host?.contains("noslack") == true { return .noSlack }
        return .needsApproval(URL(string: "https://slack.example/approve")!)
    }

    func slackAnswers(_ endpoint: URL) async -> Bool { approvals.bump() >= 2 }

    func whoami(_ endpoint: URL) async throws -> (id: String, name: String) { ("U0FAKESAM", "Sam Keller") }

    func open(_ url: URL) { print("fake setup: would open \(url.absoluteString)") }

    func suggestions() async -> [URL] {
        try? await Task.sleep(for: .milliseconds(300))
        return found
    }

    func gateway(_ endpoint: URL) async -> Gateway? { nil }

    /// This run's own temp folder; the app removes it at quit.
    static var runFolder: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("argo-fake-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    }

    /// A connection file that lives only for this run.
    static var connections: ConnectionFile {
        ConnectionFile(url: runFolder.appendingPathComponent("connection.json"))
    }

    /// Called at quit, after the manager shut down.
    static func removeRunFolder() {
        try? FileManager.default.removeItem(at: runFolder)
    }

    /// The connection manager of a `--fake` or `--fake setup` run: a connection file in the run
    /// folder, a login vault in memory, scripted setup. Never touches the real login,
    /// state.json or connection.json. `scenario` nil starts at setup.
    @MainActor
    static func manager(scenario: FakeSource.Scenario?, found: Bool) -> ConnectionManager {
        let connections = Self.connections
        if scenario == nil {
            try? FileManager.default.removeItem(at: connections.url)
        } else {
            try? connections.save(.gateway(listEndpoint))
        }
        let found = found ? Self.found : []
        var first = true
        return ConnectionManager(
            connections: connections, vault: LoginVault(backend: MemoryBackend()),
            makeBackend: { FakeSetup(found: found) },
            makeSession: { endpoint, _ in
                // The launch list shows the chosen scenario; a list after setup shows a few rows.
                defer { first = false }
                return FakeSource(scenario: first ? scenario ?? .few : .few, endpoint: endpoint)
            })
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() -> Int { lock.withLock { n += 1; return n } }
    }
}
