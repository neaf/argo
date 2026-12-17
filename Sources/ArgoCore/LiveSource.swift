import Foundation

/// The real `ItemSource`: polls Slack through the gateway and persists state.
///
/// Opens the gateway sign-in by itself when signed out (at launch, or when the login stops
/// working), at most once per signed-out episode; after that only the user's Sign in click opens
/// it. Slack's approval page opens from `signIn()` or right after a sign-in.
@MainActor public final class LiveSource: ItemSource {
    public private(set) var rows: [DisplayRow] = []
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
    private var lastAddressed: AddressedAction?
    private let avatars: AvatarCache?
    private let readTeamId: @Sendable (String?) -> String?
    private var avatarFiles: [String: URL] = [:]
    private var avatarTask: Task<Void, Never>?
    private var loop: Task<Void, Never>?
    private var signingIn: Task<Void, Error>?
    private var signInFailed = false
    /// Slack's approval link, held until the user clicks Sign in.
    private var pendingApproval: URL?
    /// The user just signed in, so the first approval link may open without another click.
    private var mayOpenApproval = false
    /// Open the sign-in without a click when signed out (the app: yes; tests opt in).
    private let autoSignIn: Bool
    /// The automatic sign-in already ran in this signed-out episode; reset by a successful sign-in.
    private var autoSignInUsed = false

    public convenience init(gateway: Gateway, store: Store = Store()) {
        let slack = gateway.slack
        let auth = gateway.auth
        // Photos come from public URLs: plain session, no gateway token.
        let avatars = AvatarCache(directory: AvatarCache.defaultDirectory,
                                  lookup: { ids in try await slack.avatarURLs(for: ids) },
                                  transport: URLSessionTransport())
        self.init(gateway: gateway, fetcher: slack, store: store, signedIn: gateway.hasCredentials,
                  whoami: { try await slack.whoami() },
                  login: { try await auth.login(openBrowser: Gateway.openInBrowser) },
                  openURL: Gateway.openInBrowser, avatars: avatars, readTeamId: { host in SlackLinks.readTeamId(permalinkHost: host) },
                  autoSignIn: true)
    }

    /// Test seam: any fetcher, identity, login, URL opener and avatar cache. `openURL` has no
    /// default, so a test that leaves it out does not compile instead of opening a browser.
    public init(gateway: Gateway? = nil, fetcher: ItemFetching, store: Store, signedIn: Bool = true,
                whoami: @escaping @Sendable () async throws -> (id: String, name: String),
                login: @escaping @Sendable () async throws -> Void,
                openURL: @escaping @Sendable (URL) -> Void,
                avatars: AvatarCache? = nil,
                readTeamId: @escaping @Sendable (_ permalinkHost: String?) -> String? = { _ in nil },
                autoSignIn: Bool = false) {
        self.readTeamId = readTeamId
        self.autoSignIn = autoSignIn
        self.status = signedIn ? .ok(lastCheck: .distantPast) : .signedOut
        self.gateway = gateway
        self.poller = Poller(fetcher: fetcher)
        self.store = store
        self.whoami = whoami
        self.login = login
        self.openURL = openURL
        self.avatars = avatars
        self.state = store.load()
        self.rows = state.rows
        if let avatars {
            avatarTask = Task { [weak self] in
                let files = await avatars.files()
                guard let self else { return }
                self.avatarTask = nil
                self.avatarFiles = files
                if !files.isEmpty { self.onChange?() }
            }
        }
    }

    public func avatarFile(for userId: String) -> URL? { avatarFiles[userId] }

    public var slackTeamId: String? { state.teamId }

    /// Reads the team id from the Slack app once (kept in state.json), when a permalink names the workspace.
    private func resolveTeamId() {
        guard state.teamId == nil else { return }
        let host = state.openItems.lazy.compactMap { $0.permalink?.host }.first
        state.teamId = readTeamId(host)
    }

    /// Senders shown in the list, and for a group DM another member for the back photo.
    nonisolated static func avatarIds(_ rows: [DisplayRow]) -> [String] {
        rows.flatMap { row in [row.last.authorId] + row.last.participantIds.filter { $0 != row.last.authorId }.prefix(1) }
    }

    /// Fetches missing or stale photos in the background, one refresh at a time.
    private func refreshAvatars() {
        guard let avatars, avatarTask == nil else { return }
        let ids = Self.avatarIds(rows)
        avatarTask = Task { [weak self] in
            let files = await avatars.refresh(ids)
            guard let self else { return }
            self.avatarTask = nil
            if files != self.avatarFiles {
                self.avatarFiles = files
                self.onChange?()
            }
        }
    }

    /// Starts polling if a login exists (call once at launch). Signed out, it opens the sign-in
    /// once by itself, then waits for `signIn()`.
    public func start() {
        guard status != .signedOut else { return signInAutomatically() }
        guard loop == nil else { return }
        loop = Task { [weak self] in await self?.run() }
    }

    /// The once-per-episode automatic sign-in; never while a sign-in is already waiting.
    private func signInAutomatically() {
        guard autoSignIn, !autoSignInUsed, signingIn == nil else { return }
        autoSignInUsed = true
        Task { [weak self] in await self?.signIn() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    public func markAddressed(_ rowId: DisplayRow.ID) {
        guard let action = state.markAddressed(rowId) else { return }
        lastAddressed = action
        commit()
    }

    public func undoLastAddressed() {
        guard let action = lastAddressed else { return }
        lastAddressed = nil
        state.restore(action)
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
        autoSignInUsed = false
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
        resolveTeamId()
        status = .ok(lastCheck: Date())
        pendingApproval = nil
        mayOpenApproval = false
        commit()
        refreshAvatars()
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
                signInAutomatically()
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
        rows = state.rows
        try? store.save(state)
        onChange?()
    }
}

// MARK: Setup and Sign out

extension LiveSource {
    /// The signed-in person's Slack name, once Argo has read it.
    public var selfName: String? { state.selfName }

    /// Sign out from the menu: the login leaves the keychain, polling stops, and the browser does
    /// not open by itself (only Sign in opens it again). The list stays as it was.
    public func signOut() async {
        stop()
        signingIn?.cancel()
        signingIn = nil
        pendingApproval = nil
        signInFailed = false
        autoSignInUsed = true
        try? await gateway?.auth.signOut()
        update(.signedOut)
    }
}
