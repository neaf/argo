import ArgoCore
import Foundation

/// The list before any connection exists: empty, signed out, offers nothing. Setup covers it.
@MainActor
final class IdleSource: ItemSource {
    let rows: [DisplayRow] = []
    let status: SourceStatus = .signedOut
    var onChange: (() -> Void)?
    var canSignIn: Bool { false }
    func markAddressed(_ rowId: DisplayRow.ID) {}
    func undoLastAddressed() {}
    func signIn() async {}
}

/// `--fake setup`: setup's states with scripted answers, no network, no keychain, no browser.
/// The address picks the path: "typo" can't be reached, "notmcp" is not an MCP server,
/// "closed" times out in the browser, "noslack" has no Slack; anything else asks for Slack's
/// approval once, then works. Claude Code's config "holds" `found` (`--fake setup none`: nothing).
enum FakeSetup {
    static let found = ["https://mcp-gateway.northwind.example/mcp", "https://tools.contoso.example/mcp/sse"]
        .compactMap(URL.init(string:))

    static func backend(found: [URL] = FakeSetup.found) -> SetupBackend {
        let approvals = Counter()
        return SetupBackend(
            check: { url in
                try? await Task.sleep(for: .seconds(1))
                let host = url.host ?? ""
                if host.contains("typo") { return .unreachable }
                if host.contains("notmcp") { return .notMCP }
                return .ok(url.path.isEmpty || url.path == "/" ? url.appendingPathComponent("mcp") : url)
            },
            signIn: { url, beforeSave in
                try await Task.sleep(for: .seconds(2.5))
                if url.host?.contains("closed") == true { throw GatewayError.signInTimedOut }
                await beforeSave()
            },
            confirmSlack: { url in
                try await Task.sleep(for: .seconds(1))
                if url.host?.contains("noslack") == true { return .noSlack }
                return .needsApproval(URL(string: "https://slack.example/approve")!)
            },
            slackAnswers: { _ in approvals.bump() >= 2 },
            whoami: { _ in "Sam Keller" },
            openURL: { print("fake setup: would open \($0.absoluteString)") },
            suggestions: {
                try? await Task.sleep(for: .milliseconds(300))
                return found
            })
    }

    /// A connection file that lives only for this run.
    static var connections: ConnectionStore {
        ConnectionStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("argo-fake-\(ProcessInfo.processInfo.processIdentifier)/connection.json"))
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() -> Int { lock.withLock { n += 1; return n } }
    }
}
