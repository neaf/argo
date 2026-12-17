import Foundation

/// What setup needs from the outside world: the real gateway in the app, scripted answers for
/// `--fake setup` and tests.
public struct SetupBackend: Sendable {
    public var check: @Sendable (URL) async -> AddressCheckResult
    /// The browser sign-in for an endpoint; calls `beforeSave` right before the login is written.
    public var signIn: @Sendable (_ endpoint: URL, _ beforeSave: @escaping @Sendable () async -> Void) async throws -> Void
    public var confirmSlack: @Sendable (URL) async throws -> SlackAccessResult
    /// While Slack's approval page is open: whether Slack answers yet.
    public var slackAnswers: @Sendable (URL) async -> Bool
    /// The signed-in person's display name.
    public var whoami: @Sendable (URL) async throws -> String
    public var openURL: @Sendable (URL) -> Void
    /// Gateway addresses found on this Mac (Claude Code's config), offered on the address step.
    public var suggestions: @Sendable () async -> [URL]

    public init(check: @escaping @Sendable (URL) async -> AddressCheckResult,
                signIn: @escaping @Sendable (URL, @escaping @Sendable () async -> Void) async throws -> Void,
                confirmSlack: @escaping @Sendable (URL) async throws -> SlackAccessResult,
                slackAnswers: @escaping @Sendable (URL) async -> Bool,
                whoami: @escaping @Sendable (URL) async throws -> String,
                openURL: @escaping @Sendable (URL) -> Void,
                suggestions: @escaping @Sendable () async -> [URL] = { [] }) {
        self.check = check
        self.signIn = signIn
        self.confirmSlack = confirmSlack
        self.slackAnswers = slackAnswers
        self.whoami = whoami
        self.openURL = openURL
        self.suggestions = suggestions
    }

    /// The real gateway, one `Gateway` per endpoint so the MCP session carries across steps.
    /// Each endpoint's login goes to its own entry in `vault`.
    public static func live(vault: LoginVault) -> SetupBackend {
        let gateways = GatewayCache(vault: vault)
        return SetupBackend(
            check: { await AddressCheck.check($0) },
            signIn: { endpoint, beforeSave in
                try await gateways[endpoint].auth.login(openBrowser: Gateway.openInBrowser, beforeSave: beforeSave)
            },
            confirmSlack: { try await SlackAccess.confirm(gateways[$0].mcp) },
            slackAnswers: { await SlackAccess.answers(gateways.reader($0)) },
            whoami: { try await gateways.reader($0).whoami().name },
            openURL: Gateway.openInBrowser,
            suggestions: {
                await Task.detached(priority: .utility) {
                    ClaudeCodeConfig.suggestions(home: FileManager.default.homeDirectoryForCurrentUser)
                }.value
            })
    }
}

private final class GatewayCache: @unchecked Sendable {
    private let lock = NSLock()
    private let vault: LoginVault
    private var gateways: [URL: (gateway: Gateway, reader: SlackReader)] = [:]
    init(vault: LoginVault) { self.vault = vault }
    subscript(endpoint: URL) -> Gateway { entry(endpoint).gateway }
    /// One Slack reader per endpoint, so its Slack server check runs once.
    func reader(_ endpoint: URL) -> SlackReader { entry(endpoint).reader }
    private func entry(_ endpoint: URL) -> (gateway: Gateway, reader: SlackReader) {
        lock.withLock {
            if let e = gateways[endpoint] { return e }
            let g = Gateway(endpoint: endpoint, vault: vault)
            let e = (gateway: g, reader: SlackReader(tools: g.mcp))
            gateways[endpoint] = e
            return e
        }
    }
}

/// The guided first open: address, check, browser sign-in, keychain line,
/// Slack check, then the result. The window draws `snapshot`; nothing here touches AppKit.
@MainActor public final class SetupFlow {
    public enum Stage: Equatable, Sendable {
        /// The address field (with `problem` when the last try failed).
        case connect
        case checking
        /// Waiting for the gateway sign-in in the browser.
        case browser
        /// Signed in; the keychain line shows before the first write.
        case saving
        /// Reading the gateway's tools, switching Slack on.
        case slack
        /// Slack's own approval page is open.
        case approval
        /// No answer from the browser in time.
        case timedOut
        case noSlack
        /// Signed in and Slack answers: the result step.
        case found
    }

    public enum Problem: Equatable, Sendable {
        case invalid
        case unreachable(host: String)
        case notMCP
        case failed(String)
    }

    public enum Mark: Equatable, Sendable { case done, now, todo }

    public struct Snapshot: Equatable, Sendable {
        public var stage: Stage = .connect
        public var address = ""
        public var problem: Problem?
        /// The checked endpoint's host, once known.
        public var host = ""
        public var signedInAs: String?
        /// Opened from the menu's Change connection…: Cancel goes back to the list.
        public var isChange = false
        /// Addresses found in Claude Code's config, at most 3.
        public var found: [URL] = []

        public init(stage: Stage = .connect, address: String = "", problem: Problem? = nil, host: String = "",
                    signedInAs: String? = nil, isChange: Bool = false, found: [URL] = []) {
            self.stage = stage
            self.address = address
            self.problem = problem
            self.host = host
            self.signedInAs = signedInAs
            self.isChange = isChange
            self.found = found
        }

        /// The found addresses worth offering: not the one already in the field.
        public var suggestions: [URL] {
            let typed = GatewayAddress.parse(address)
            return found.filter { $0 != typed }
        }

        /// The steps the card lists while Argo works, each done, running or still to come.
        public var progress: [(mark: Mark, text: String)] {
            switch stage {
            case .checking:
                return [(.now, "Checking the address"), (.todo, "Sign in in your browser"), (.todo, "Look back 24 hours")]
            // Only what the person sees or does: saving the login and switching Slack on happen
            // without them, so they fold into "Connect to Slack".
            case .browser:
                return [(.done, "Address checked"), (.now, "Sign in in your browser"),
                        (.todo, "Connect to Slack"), (.todo, "Look back 24 hours")]
            case .saving, .slack:
                return [(.done, "Address checked"), (.done, "Signed in"),
                        (.now, "Connect to Slack"), (.todo, "Look back 24 hours")]
            case .approval:
                return [(.done, "Address checked"), (.done, "Signed in"),
                        (.now, "Let the gateway read Slack for you"), (.todo, "Look back 24 hours")]
            case .timedOut:
                return [(.done, "Address checked"), (.todo, "Sign in in your browser"),
                        (.todo, "Connect to Slack"), (.todo, "Look back 24 hours")]
            case .connect, .noSlack, .found:
                return []
            }
        }

        /// The step strip at the card's foot: 0 Connect, 1 Sign in, 2 Check (3: all done).
        public var step: Int {
            switch stage {
            case .connect, .checking: 0
            case .browser, .saving, .slack, .approval, .timedOut, .noSlack: 1
            case .found: 3
            }
        }
    }

    public private(set) var snapshot: Snapshot { didSet { if snapshot != oldValue { onChange?() } } }
    public var onChange: (() -> Void)?
    /// Setup worked: the connection is saved; the app starts the list on it.
    public var onConnected: ((Connection) -> Void)?

    /// How long the keychain line stays up before the write, so it is read before macOS asks.
    public var keychainPause: Duration = LoginStorage.kind == .file ? .zero : .milliseconds(1200)
    /// How long Argo waits for Slack's approval page, and how often it looks.
    public var approvalTimeout: Duration = .seconds(300)
    public var approvalInterval: Duration = .seconds(4)

    private let backend: SetupBackend
    private let connections: ConnectionFile
    private var endpoint: URL?
    private var approvalURL: URL?
    private var task: Task<Void, Never>?

    /// `problem` opens the card with a failure already shown (a saved connection Argo can't read).
    public init(backend: SetupBackend, connections: ConnectionFile,
                address: String = "", isChange: Bool = false, problem: Problem? = nil) {
        self.backend = backend
        self.connections = connections
        self.snapshot = Snapshot(address: address, problem: problem, isChange: isChange)
        Task { [weak self] in
            let found = await backend.suggestions()
            guard let self, !found.isEmpty else { return }
            self.snapshot.found = Array(found.prefix(3))
        }
    }

    // MARK: Actions

    public func setAddress(_ text: String) {
        guard text != snapshot.address else { return }
        snapshot.address = text
        snapshot.problem = nil
    }

    /// "Sign in to Slack": check the address, then sign in.
    public func submit() {
        guard snapshot.stage == .connect || snapshot.stage == .timedOut else { return }
        guard snapshot.stage == .connect || endpoint == nil else { return startSignIn() }
        guard let url = GatewayAddress.parse(snapshot.address) else {
            snapshot.problem = .invalid
            return
        }
        snapshot.problem = nil
        snapshot.host = url.host ?? ""
        snapshot.stage = .checking
        run { flow in
            let result = await flow.backend.check(url)
            guard !Task.isCancelled else { return }
            switch result {
            case .ok(let endpoint):
                flow.endpoint = endpoint
                flow.snapshot.host = endpoint.host ?? ""
                flow.startSignIn()
            case .unreachable:
                flow.snapshot.stage = .connect
                flow.snapshot.problem = .unreachable(host: url.host ?? flow.snapshot.address)
            case .notMCP:
                flow.snapshot.stage = .connect
                flow.snapshot.problem = .notMCP
            }
        }
    }

    /// "Use" on a found address: fills the field and checks it, as Sign in to Slack does.
    public func use(_ suggestion: URL) {
        guard snapshot.stage == .connect else { return }
        setAddress(suggestion.absoluteString)
        submit()
    }

    /// Cancel: back to the address, which stays as typed.
    public func cancel() {
        task?.cancel()
        task = nil
        snapshot.stage = .connect
        snapshot.problem = nil
    }

    /// "Open again": a fresh sign-in page, or Slack's approval page again.
    public func openAgain() {
        switch snapshot.stage {
        case .browser, .saving, .timedOut: startSignIn()
        case .approval: if let approvalURL { backend.openURL(approvalURL) }
        default: break
        }
    }

    /// "Check again" on the no-Slack state.
    public func checkAgain() {
        guard snapshot.stage == .noSlack, let endpoint else { return }
        confirmSlack(endpoint)
    }

    /// "Change connection" from a failure state: back to the address field.
    public func changeConnection() { cancel() }

    // MARK: Steps

    private func startSignIn() {
        guard let endpoint else { return }
        snapshot.stage = .browser
        let pause = keychainPause
        run { flow in
            do {
                try await flow.backend.signIn(endpoint) { @Sendable in
                    await MainActor.run { flow.snapshot.stage = .saving }
                    try? await Task.sleep(for: pause)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if error as? GatewayError == .signInTimedOut {
                    flow.snapshot.stage = .timedOut
                } else {
                    flow.snapshot.stage = .connect
                    flow.snapshot.problem = .failed("Sign-in didn't finish: \(error)")
                }
                return
            }
            guard !Task.isCancelled else { return }
            flow.confirmSlack(endpoint)
        }
    }

    private func confirmSlack(_ endpoint: URL) {
        snapshot.stage = .slack
        run { flow in
            do {
                switch try await flow.backend.confirmSlack(endpoint) {
                case .ready:
                    await flow.finish(endpoint)
                case .noSlack:
                    flow.snapshot.stage = .noSlack
                case .needsApproval(let url):
                    flow.approvalURL = url
                    flow.backend.openURL(url)
                    flow.snapshot.stage = .approval
                    await flow.waitForApproval(endpoint)
                }
            } catch {
                guard !Task.isCancelled else { return }
                flow.snapshot.stage = .connect
                flow.snapshot.problem = .failed("Can't read Slack through this gateway: \(error)")
            }
        }
    }

    private func waitForApproval(_ endpoint: URL) async {
        let deadline = ContinuousClock.now + approvalTimeout
        while !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: approvalInterval)
            guard !Task.isCancelled else { return }
            if await backend.slackAnswers(endpoint) {
                guard !Task.isCancelled else { return }
                return await finish(endpoint)
            }
        }
        if !Task.isCancelled { snapshot.stage = .timedOut }
    }

    private func finish(_ endpoint: URL) async {
        let name = try? await backend.whoami(endpoint)
        guard !Task.isCancelled else { return }
        let connection = Connection.companyGateway(endpoint)
        try? connections.save(connection)
        snapshot.signedInAs = name
        snapshot.host = connection.host
        snapshot.stage = .found
        onConnected?(connection)
    }

    private func run(_ body: @escaping @MainActor (SetupFlow) async -> Void) {
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            await body(self)
        }
    }

    // MARK: Offscreen rendering

    public func debugSet(_ snapshot: Snapshot) { self.snapshot = snapshot }
}
