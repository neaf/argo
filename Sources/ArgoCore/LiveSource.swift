import Foundation

/// The real `ItemSource`: polls Slack through the gateway and persists state.
@MainActor public final class LiveSource: ItemSource {
    public private(set) var items: [Item] = []
    public private(set) var status: SourceStatus = .signedOut
    public var onChange: (() -> Void)?

    private let gateway: Gateway?
    private let poller: Poller
    private let store: Store
    private let whoami: @Sendable () async throws -> (id: String, name: String)
    private let login: @Sendable () async throws -> Void
    private var state: ArgoState
    private var lastAddressed: Item?
    private var loop: Task<Void, Never>?

    public convenience init(gateway: Gateway = Gateway(), store: Store = Store()) {
        let slack = gateway.slack
        let auth = gateway.auth
        self.init(gateway: gateway, fetcher: slack, store: store, signedIn: gateway.hasCredentials,
                  whoami: { try await slack.whoami() },
                  login: { try await auth.login(openBrowser: Gateway.openInBrowser) })
    }

    /// Test seam: any fetcher, identity and login.
    public init(gateway: Gateway? = nil, fetcher: ItemFetching, store: Store, signedIn: Bool = true,
                whoami: @escaping @Sendable () async throws -> (id: String, name: String),
                login: @escaping @Sendable () async throws -> Void) {
        self.status = signedIn ? .ok(lastCheck: .distantPast) : .signedOut
        self.gateway = gateway
        self.poller = Poller(fetcher: fetcher)
        self.store = store
        self.whoami = whoami
        self.login = login
        self.state = store.load()
        self.items = state.openItems
    }

    /// Starts polling if a login exists (call once at launch).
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

    public func signIn() async {
        do {
            try await login()
            await gateway?.mcp.reset()
            stop()
            setStatus(.ok(lastCheck: .distantPast))
            start()
        } catch {
            setStatus(.error("Sign-in failed: \(error)"))
        }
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
        commit()
    }

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            do {
                try await pollOnce()
                failures = 0
            } catch GatewayError.signedOut {
                setStatus(.signedOut)
                loop = nil
                return
            } catch is CancellationError {
                return
            } catch GatewayError.slackAuthorization(let url) {
                // The gateway enabled Slack for this client but Slack wants its own consent.
                failures += 1
                if failures == 1 { Gateway.openInBrowser(url) }
                setStatus(.error("Approve Slack access in the browser, then wait for the next check"))
            } catch {
                failures += 1
                setStatus(.error(String(describing: error)))
            }
            try? await Task.sleep(for: .seconds(Poller.delay(afterFailures: failures)))
        }
    }

    private func setStatus(_ new: SourceStatus) {
        guard status != new else { return }
        status = new
        onChange?()
    }

    private func commit() {
        items = state.openItems
        try? store.save(state)
        onChange?()
    }
}
