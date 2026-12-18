import Foundation

/// What setup needs from the outside world: the real gateway in the app (`LiveSetupBackend`),
/// scripted answers for `--fake setup` and tests.
public protocol SetupBackend: Sendable {
    func check(_ url: URL) async -> AddressCheckResult
    /// The browser sign-in for an endpoint; calls `beforeSave` right before the login is written.
    func signIn(_ endpoint: URL, beforeSave: @escaping @Sendable () async -> Void) async throws
    /// After sign-in: the gateway's portal tools and its Slack server (one toggle at most).
    func slackAccess(_ endpoint: URL) async throws -> SlackAccessResult
    /// While Slack's approval page is open: whether Slack answers yet. Never toggles.
    func slackAnswers(_ endpoint: URL) async -> Bool
    /// The signed-in Slack user.
    func whoami(_ endpoint: URL) async throws -> (id: String, name: String)
    func open(_ url: URL)
    /// Gateway addresses found on this Mac (Claude Code's config), offered on the address step.
    func suggestions() async -> [URL]
    /// The gateway setup signed in with, so the new list goes on in the same MCP session.
    /// Nil when there is none (scripted answers).
    func gateway(_ endpoint: URL) async -> Gateway?
}

/// The guided setup: address, check, browser sign-in, keychain line, Slack check, then the
/// result. It saves nothing: once Slack answers it asks `connect` (the `ConnectionManager`),
/// which may ask for a confirmation first. The window draws `snapshot`; nothing here touches
/// AppKit.
@MainActor public final class SetupFlow {
    public enum Stage: Equatable, Sendable {
        /// The address field (with `problem` when the last try failed).
        case connect
        case checking
        /// Waiting for the gateway sign-in in the browser.
        case browser
        /// Signed in; the keychain line shows before the first write.
        case saving
        /// Reading the gateway's tools, switching Slack on, saving the connection.
        case slack
        /// Slack's own approval page is open.
        case approval
        /// No answer from the browser sign-in in time.
        case timedOut
        /// Slack's approval did not come in time; the login stays, Check again looks once more.
        case approvalTimedOut
        case noSlack
        /// The current list still has rows waiting and the new connection starts a new one.
        case confirmNewList(openCount: Int, oldHost: String)
        /// Signed in and Slack answers: the result step.
        case found
    }

    public enum Problem: Equatable, Sendable {
        /// The field holds no web address.
        case invalid
        case message(UserMessage)
    }

    public enum Mark: Equatable, Sendable { case done, now, todo }

    /// What the manager did with a found connection.
    public enum ConnectOutcome: Equatable, Sendable {
        case connected
        /// Ask before the current list is replaced.
        case confirmFirst(openCount: Int, oldHost: String)
        case failed(UserMessage)
    }

    /// Saves the connection and switches the list to it; `confirmed` once the person agreed to
    /// a new list.
    public typealias Connect = @MainActor (_ endpoint: URL, _ userId: String?, _ confirmed: Bool) async -> ConnectOutcome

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
            case .approvalTimedOut:
                return [(.done, "Address checked"), (.done, "Signed in"),
                        (.todo, "Let the gateway read Slack for you"), (.todo, "Look back 24 hours")]
            case .connect, .noSlack, .confirmNewList, .found:
                return []
            }
        }

        /// The step strip at the card's foot: 0 Connect, 1 Sign in (the Slack and approval
        /// stages too), 2 Check (only the new-list question, once Slack answered), 3 all done.
        public var step: Int {
            switch stage {
            case .connect, .checking: 0
            case .browser, .saving, .slack, .approval, .timedOut, .approvalTimedOut, .noSlack: 1
            case .confirmNewList: 2
            case .found: 3
            }
        }
    }

    public private(set) var snapshot: Snapshot { didSet { if snapshot != oldValue { onChange?() } } }
    public var onChange: (() -> Void)?
    /// Endpoints whose login this flow saved (or was about to save when it was cancelled), so the
    /// manager can delete the ones no list uses.
    public private(set) var signedIn: Set<URL> = []

    /// How long the keychain line stays up before the write, so it is read before macOS asks.
    public var keychainPause: Duration = LoginStorage.kind == .file ? .zero : .milliseconds(1200)
    /// How long Argo waits for Slack's approval page, and how often it looks.
    public var approvalTimeout: Duration = SetupFlow.defaultApprovalTimeout
    /// The approval wait of the app's setup; the card's text names it.
    public static let defaultApprovalTimeout: Duration = .seconds(300)
    public var approvalInterval: Duration = .seconds(4)

    private let backend: SetupBackend
    private let connect: Connect
    private var endpoint: URL?
    private var approvalURL: URL?
    private var user: (id: String, name: String)?
    private var task: Task<Void, Never>?
    private var suggestionsTask: Task<Void, Never>?

    /// `problem` opens the card with a failure already shown (a saved connection Argo can't read).
    public init(backend: SetupBackend, connect: @escaping Connect,
                address: String = "", isChange: Bool = false, problem: Problem? = nil) {
        self.backend = backend
        self.connect = connect
        self.snapshot = Snapshot(address: address, problem: problem, isChange: isChange)
        suggestionsTask = Task { [weak self] in
            let found = await backend.suggestions()
            guard let self, !Task.isCancelled, !found.isEmpty else { return }
            self.snapshot.found = Array(found.prefix(3))
        }
    }

    // MARK: Actions

    public func setAddress(_ text: String) {
        guard text != snapshot.address else { return }
        snapshot.address = text
        snapshot.problem = nil
    }

    /// Fills an empty address field with a gateway signed in to before (a setup that did not
    /// finish); a typed address or a shown problem wins, except the unreadable-connection line
    /// setup opens with.
    public func prefill(_ endpoint: URL) {
        guard snapshot.stage == .connect, snapshot.address.isEmpty,
              snapshot.problem == nil || snapshot.problem == .message(.connectionUnreadable) else { return }
        snapshot.address = endpoint.absoluteString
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
                flow.snapshot.problem = .message(.unreachable(host: url.host ?? flow.snapshot.address))
            case .notMCP:
                flow.snapshot.stage = .connect
                flow.snapshot.problem = .message(.notMCP)
            }
        }
    }

    /// "Use" on a found address: fills the field and checks it, as Sign in to Slack does.
    public func use(_ suggestion: URL) {
        guard snapshot.stage == .connect else { return }
        setAddress(suggestion.absoluteString)
        submit()
    }

    /// Back to the address, which stays as typed.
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
        case .approval, .approvalTimedOut: if let approvalURL { backend.open(approvalURL) }
        default: break
        }
    }

    /// "Check again": on no Slack, the Slack check once more; after the approval wait, Slack's
    /// answer once more with the login setup already has (no new sign-in).
    public func checkAgain() {
        guard let endpoint else { return }
        switch snapshot.stage {
        case .noSlack: confirmSlack(endpoint)
        case .approvalTimedOut:
            snapshot.stage = .approval
            run { flow in await flow.waitForApproval(endpoint, lookFirst: true) }
        default: break
        }
    }

    /// "Start a new list" on the confirm step.
    public func confirmNewList() {
        guard case .confirmNewList = snapshot.stage, let endpoint else { return }
        snapshot.stage = .slack
        run { flow in await flow.requestConnect(endpoint, confirmed: true) }
    }

    /// "Change connection" from a failure state: back to the address field.
    public func changeConnection() { cancel() }

    /// For good: cancels and awaits the running step, so nothing changes after it returns.
    public func close() async {
        suggestionsTask?.cancel()
        let running = task
        running?.cancel()
        task = nil
        await running?.value
        await suggestionsTask?.value
    }

    // MARK: Steps

    private func startSignIn() {
        guard let endpoint else { return }
        snapshot.stage = .browser
        let pause = keychainPause
        run { flow in
            do {
                try await flow.backend.signIn(endpoint) { @Sendable in
                    await MainActor.run {
                        flow.signedIn.insert(endpoint)
                        flow.snapshot.stage = .saving
                    }
                    try? await Task.sleep(for: pause)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if error as? GatewayError == .signInTimedOut {
                    flow.snapshot.stage = .timedOut
                } else {
                    flow.snapshot.stage = .connect
                    flow.snapshot.problem = .message(UserMessage(signInError: error, host: flow.snapshot.host))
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
                switch try await flow.backend.slackAccess(endpoint) {
                case .ready:
                    guard !Task.isCancelled else { return }
                    await flow.finish(endpoint)
                case .noSlack:
                    guard !Task.isCancelled else { return }
                    flow.snapshot.stage = .noSlack
                case .needsApproval(let url):
                    guard !Task.isCancelled else { return }
                    flow.approvalURL = url
                    flow.backend.open(url)
                    flow.snapshot.stage = .approval
                    await flow.waitForApproval(endpoint, lookFirst: false)
                }
            } catch {
                guard !Task.isCancelled else { return }
                flow.snapshot.stage = .connect
                flow.snapshot.problem = .message(UserMessage(pollError: error, host: flow.snapshot.host))
            }
        }
    }

    /// Looks every `approvalInterval` until Slack answers or `approvalTimeout` passes.
    private func waitForApproval(_ endpoint: URL, lookFirst: Bool) async {
        let deadline = ContinuousClock.now + approvalTimeout
        var look = lookFirst
        while !Task.isCancelled {
            if !look {
                guard ContinuousClock.now < deadline else { break }
                try? await Task.sleep(for: approvalInterval)
                guard !Task.isCancelled else { return }
            }
            look = false
            if await backend.slackAnswers(endpoint) {
                guard !Task.isCancelled else { return }
                return await finish(endpoint)
            }
        }
        if !Task.isCancelled { snapshot.stage = .approvalTimedOut }
    }

    /// Slack answers: who is signed in, then the manager saves the connection.
    private func finish(_ endpoint: URL) async {
        // The name is for the result step; the list asks Slack again on its first poll.
        user = try? await backend.whoami(endpoint)
        guard !Task.isCancelled else { return }
        await requestConnect(endpoint, confirmed: false)
    }

    private func requestConnect(_ endpoint: URL, confirmed: Bool) async {
        let outcome = await connect(endpoint, user?.id, confirmed)
        switch outcome {
        case .connected:
            snapshot.signedInAs = user?.name
            snapshot.host = endpoint.host ?? endpoint.absoluteString
            snapshot.stage = .found
        case .confirmFirst(let count, let oldHost):
            guard !Task.isCancelled else { return }
            snapshot.stage = .confirmNewList(openCount: count, oldHost: oldHost)
        case .failed(let message):
            guard !Task.isCancelled else { return }
            snapshot.stage = .connect
            snapshot.problem = .message(message)
        }
    }

    private func run(_ body: @escaping @MainActor (SetupFlow) async -> Void) {
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            await body(self)
        }
    }
}
