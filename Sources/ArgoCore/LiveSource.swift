import Foundation

/// The real `ItemSource`: polls Slack through the gateway and persists state.
///
/// Never opens a browser on its own: the gateway sign-in and Slack's approval page open only from
/// `signIn()` (the user clicked Sign in), or right after such a sign-in.
@MainActor public final class LiveSource: ItemSource {
    public private(set) var items: [Item] = []
    public private(set) var status: SourceStatus = .signedOut
    public var onChange: (() -> Void)?

    public var canSignIn: Bool {
        status == .signedOut || signInFailed || pendingApproval != nil || signingIn != nil
    }

    static let browserWaiting = "Finish signing in in your browser"
    static let approvalWaiting = "Approve Slack access in the browser; Argo checks again shortly"
    static let approvalNeeded = "Slack needs your approval: click Sign in"

    private let gateway: Gateway?
    private let poller: Poller
    private let store: Store
    private let whoami: @Sendable () async throws -> (id: String, name: String)
    private let login: @Sendable () async throws -> Void
    private let openURL: @Sendable (URL) -> Void
    private var state: ArgoState
    private var lastAddressed: Item?
    private var loop: Task<Void, Never>?
    private var signingIn: Task<Void, Error>?
    private var signInFailed = false
    /// Slack's approval link, held until the user clicks Sign in.
    private var pendingApproval: URL?
    /// The user just signed in, so the first approval link may open without another click.
    private var mayOpenApproval = false

    public convenience init(gateway: Gateway = Gateway(), store: Store = Store()) {
        let slack = gateway.slack
        let auth = gateway.auth
        self.init(gateway: gateway, fetcher: slack, store: store, signedIn: gateway.hasCredentials,
                  whoami: { try await slack.whoami() },
                  login: { try await auth.login(openBrowser: Gateway.openInBrowser) })
    }

    /// Test seam: any fetcher, identity, login and URL opener.
    public init(gateway: Gateway? = nil, fetcher: ItemFetching, store: Store, signedIn: Bool = true,
                whoami: @escaping @Sendable () async throws -> (id: String, name: String),
                login: @escaping @Sendable () async throws -> Void,
                openURL: @escaping @Sendable (URL) -> Void = Gateway.openInBrowser) {
        self.status = signedIn ? .ok(lastCheck: .distantPast) : .signedOut
        self.gateway = gateway
        self.poller = Poller(fetcher: fetcher)
        self.store = store
        self.whoami = whoami
        self.login = login
        self.openURL = openURL
        self.state = store.load()
        self.items = state.openItems
    }

    /// Starts polling if a login exists (call once at launch). Signed out, it waits for `signIn()`.
    public func start() {
        guard loop == nil, status != .signedOut else { return }
        loop = Task { [weak self] in await self?.run() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    public func markAddressed(_ id: Item.ID) {
        guard let item = state.markAddressed(id) else { return }
        lastAddressed = item
        commit()
    }

    public func undoLastAddressed() {
        guard let item = lastAddressed else { return }
        lastAddressed = nil
        state.restore(item)
        commit()
    }

    /// The user clicked Sign in. Opens Slack's pending approval page if there is one, otherwise
    /// starts the gateway sign-in; a second click restarts a sign-in still waiting for the browser.
    public func signIn() async {
        if let url = pendingApproval {
            pendingApproval = nil
            openURL(url)
            update(.error(Self.approvalWaiting))
            return
        }
        signingIn?.cancel()
        let login = self.login
        let task = Task { try await login() }
        signingIn = task
        signInFailed = false
        update(.error(Self.browserWaiting))
        do {
            try await task.value
        } catch {
            guard signingIn == task else { return }  // superseded by a newer click
            signingIn = nil
            signInFailed = true
            update(.error("Sign-in failed: \(error)"))
            return
        }
        guard signingIn == task else { return }
        signingIn = nil
        await gateway?.mcp.reset()
        stop()
        mayOpenApproval = true
        update(.ok(lastCheck: .distantPast))
        start()
    }

    /// One poll now; used by the loop and by tests.
    public func pollOnce() async throws {
        if state.selfId == nil {
            let me = try await whoami()
            state.selfId = me.id
            state.selfName = me.name
        }
        let result = try await poller.poll(selfId: state.selfId!, watermark: state.watermark)
        state.merge(result.items)
        state.watermark = result.watermark
        state.pruneAddressed()
        status = .ok(lastCheck: Date())
        pendingApproval = nil
        mayOpenApproval = false
        commit()
    }

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            do {
                try await pollOnce()
                failures = 0
            } catch GatewayError.signedOut {
                update(.signedOut)
                loop = nil
                return
            } catch is CancellationError {
                return
            } catch GatewayError.slackAuthorization(let url) {
                // The gateway enabled Slack for this client but Slack wants its own consent.
                // Retry at the normal pace so the list fills soon after the user approves.
                failures = 0
                if mayOpenApproval {
                    mayOpenApproval = false
                    openURL(url)
                    update(.error(Self.approvalWaiting))
                } else {
                    // Kept so a click on Sign in (re)opens the page; the message stays as it was
                    // while the user is already approving.
                    pendingApproval = url
                    update(status == .error(Self.approvalWaiting) ? status : .error(Self.approvalNeeded))
                }
            } catch {
                failures += 1
                update(.error("Can't check Slack: \(error)"))
            }
            try? await Task.sleep(for: .seconds(Poller.delay(afterFailures: failures)))
        }
    }

    /// Sets the status and tells the UI (also when only `canSignIn` changed).
    private func update(_ new: SourceStatus) {
        status = new
        onChange?()
    }

    private func commit() {
        items = state.openItems
        try? store.save(state)
        onChange?()
    }
}
