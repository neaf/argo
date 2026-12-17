import Foundation

/// The real `ItemSource`: polls Slack through the gateway and keeps the list in `state.json`.
///
/// Opens the gateway sign-in by itself when signed out (at launch, or when the login stops
/// working), at most once per signed-out episode; after that only the user's Sign in click opens
/// it. Slack's approval page opens from `signIn()` or right after a sign-in.
///
/// The saved list is read and written through `StateFile`, off the main thread. It belongs to
/// this connection's endpoint and Slack user: whoami runs on the first poll and after every
/// sign-in, and another user's list is set aside for a fresh one.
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
    static let saveFailed = "Argo can't save its list; changes may be lost after a restart."
    static let loadFailed = "Argo can't read its saved list; changes stay in memory until Argo quits."
    static let newerVersion = "The saved list is from a newer Argo; it is left as it is and changes are not saved."
    static let unreadable = "Argo couldn't read its saved list and started a new one; the old file is kept next to it."
    static let setAside = "This sign-in is a different Slack account: Argo started a new list and kept the old one in a file."
    /// How long a one-time note about the saved list (`unreadable`, `setAside`) stays in the status.
    static let noticeDuration: TimeInterval = 300

    private let gateway: Gateway?
    private let endpoint: URL
    private let fetcher: ItemFetching
    private let stateFile: StateFile
    private let whoami: @Sendable () async throws -> (id: String, name: String)
    private let login: @Sendable () async throws -> Void
    private let openURL: @Sendable (URL) -> Void
    private let now: @Sendable () -> Date
    private var state: ListState
    private var lastAddressed: AddressedAction?
    private let avatars: AvatarCache?
    private let readSlackDesktopState: @Sendable () -> Data?
    /// Slack desktop's `root-state.json`, read at most once per source (nil: not there).
    private var slackDesktopState: Data?
    private var slackDesktopStateRead = false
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
    /// The next poll asks Slack who is signed in (first poll, and after each sign-in).
    private var needsWhoami = true

    private var loadTask: Task<Void, Never>?
    private var pendingSave: ListState?
    private var saveTask: Task<Void, Never>?
    private var closed = false
    /// A problem with the saved list that lasts: it cannot be read, is newer, or a save failed.
    private var loadProblem: String?
    private var saveProblem: String?
    /// A one-time note about the saved list and until when it shows.
    private var notice: (text: String, until: Date)?
    private var lastCheck: Date = .distantPast
    /// The status shows a storage sentence in place of `.ok`.
    private var showingStorage = false

    /// `signedIn`: whether the vault holds a login for this gateway's endpoint. `home` is where
    /// the Slack desktop app keeps its files.
    public convenience init(gateway: Gateway, paths: ArgoPaths, home: URL, signedIn: Bool) {
        let slack = SlackReader(tools: gateway.mcp)
        let auth = gateway.auth
        // Photos come from public URLs: plain session, no gateway token.
        let avatars = AvatarCache(directory: paths.avatars,
                                  lookup: { ids in try await slack.avatars(ids) },
                                  transport: URLSessionTransport())
        self.init(gateway: gateway, endpoint: gateway.endpoint, fetcher: slack, stateFile: StateFile(url: paths.state),
                  signedIn: signedIn,
                  whoami: { try await slack.whoami() },
                  login: { try await auth.login(openBrowser: Gateway.openInBrowser) },
                  openURL: Gateway.openInBrowser, avatars: avatars,
                  readSlackDesktopState: { SlackDesktop.readRootState(home: home) },
                  autoSignIn: true)
    }

    /// Test seam: any fetcher, state file, identity, login, URL opener, avatar cache and Slack
    /// desktop file. `openURL` and `stateFile` have no default, so a test that leaves one out does
    /// not compile instead of opening a browser or writing the real data folder.
    public init(gateway: Gateway? = nil, endpoint: URL, fetcher: ItemFetching, stateFile: StateFile,
                signedIn: Bool = true,
                whoami: @escaping @Sendable () async throws -> (id: String, name: String),
                login: @escaping @Sendable () async throws -> Void,
                openURL: @escaping @Sendable (URL) -> Void,
                avatars: AvatarCache? = nil,
                readSlackDesktopState: @escaping @Sendable () -> Data? = { nil },
                autoSignIn: Bool = false,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.readSlackDesktopState = readSlackDesktopState
        self.autoSignIn = autoSignIn
        self.status = signedIn ? .ok(lastCheck: .distantPast) : .signedOut
        self.gateway = gateway
        self.endpoint = endpoint
        self.fetcher = fetcher
        self.stateFile = stateFile
        self.whoami = whoami
        self.login = login
        self.openURL = openURL
        self.now = now
        self.avatars = avatars
        self.state = ListState(owner: ConnectionOwner(endpoint: endpoint))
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

    /// The team id for `slack://` links, kept in state.json once found. The Slack desktop file is
    /// read once per source, off the main thread, even when it is missing
    /// (docs/Slack desktop app.md "Team id from `root-state.json`"); the workspace is matched
    /// again on later polls as permalinks arrive.
    private func resolveTeamId() async {
        guard state.teamId == nil else { return }
        if !slackDesktopStateRead {
            slackDesktopStateRead = true
            let read = readSlackDesktopState
            slackDesktopState = await Task.detached(priority: .utility) { read() }.value
        }
        guard let slackDesktopState else { return }
        let host = state.openItems.lazy.compactMap { $0.permalink?.host }.first
        state.teamId = SlackDesktop.teamId(fromRootState: slackDesktopState, permalinkHost: host)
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

    /// Shows the saved list and starts polling if a login exists (call once at launch). Signed
    /// out, it opens the sign-in once by itself, then waits for `signIn()`.
    public func start() {
        guard !closed else { return }
        beginLoad()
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

    /// For good: stops polling and sign-in, and the state file takes no more writes, so a list
    /// that was replaced never overwrites its successor's file.
    public func close() {
        stop()
        signingIn?.cancel()
        signingIn = nil
        closed = true
        pendingSave = nil
        let file = stateFile
        Task { await file.revoke() }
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
        needsWhoami = true
        await gateway?.mcp.reset()
        stop()
        mayOpenApproval = true
        update(.ok(lastCheck: .distantPast))
        start()
    }

    // MARK: Saved list

    /// Reads the saved list once, off the main thread; the first poll waits for it.
    private func beginLoad() {
        guard loadTask == nil else { return }
        let file = stateFile, owner = ConnectionOwner(endpoint: endpoint)
        loadTask = Task { [weak self] in
            let result = await file.load(owner: owner)
            self?.applyLoad(result)
        }
    }

    /// Waits for the saved list (starting the read if needed).
    public func loadSaved() async {
        beginLoad()
        await loadTask?.value
    }

    private func applyLoad(_ result: StateLoad) {
        let fresh = ListState(owner: ConnectionOwner(endpoint: endpoint))
        switch result {
        case .loaded(let saved): state = saved
        case .fresh: state = fresh
        case .setAside:
            state = fresh
            showNotice(Self.setAside)
        case .unreadable:
            state = fresh
            showNotice(Self.unreadable)
        case .newerVersion:
            state = fresh
            loadProblem = Self.newerVersion
        case .failed:
            state = fresh
            loadProblem = Self.loadFailed
        }
        rows = state.rows
        refreshStorageStatus()
        onChange?()
    }

    private func showNotice(_ text: String) {
        notice = (text, now().addingTimeInterval(Self.noticeDuration))
    }

    /// `.ok`, unless the saved list has a problem to show: lasting ones first, then a note.
    private func okStatus() -> SourceStatus {
        if let problem = loadProblem ?? saveProblem { return .error(problem) }
        if let notice, now() < notice.until { return .error(notice.text) }
        notice = nil
        return .ok(lastCheck: lastCheck)
    }

    /// Puts a storage change in the status, unless the status shows something about Slack.
    private func refreshStorageStatus() {
        if case .ok = status {} else if !showingStorage { return }
        status = okStatus()
        if case .error = status { showingStorage = true } else { showingStorage = false }
    }

    /// Hands the newest state to the file; saves run one at a time, the latest wins.
    private func scheduleSave() {
        guard !closed else { return }
        pendingSave = state
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in await self?.drainSaves() }
    }

    private func drainSaves() async {
        while let next = pendingSave, !closed {
            pendingSave = nil
            var problem: String?
            do {
                try await stateFile.save(next)
            } catch StorageError.readOnly {
                problem = nil  // already shown as `loadProblem`
            } catch {
                problem = Self.saveFailed
            }
            if problem != saveProblem {
                saveProblem = problem
                refreshStorageStatus()
                onChange?()
            }
        }
        saveTask = nil
    }

    /// Waits until every save handed over so far is written (tests).
    public func flushSaves() async {
        while let task = saveTask { await task.value }
    }

    // MARK: Polling

    /// One poll now; used by the loop and by tests. Each query reads from its own watermark
    /// (`PollPlan`); a failure keeps what the queries before it read.
    public func pollOnce() async throws {
        await loadSaved()
        let pollStart = now()
        if needsWhoami || state.selfId == nil {
            let me = try await whoami()
            needsWhoami = false
            try await adopt(userId: me.id)
            state.selfName = me.name
        }
        guard let selfId = state.selfId else { return }
        var read = false
        do {
            for query in SlackQuery.allCases {
                let after = PollPlan.after(query, watermarks: state.watermarks, now: pollStart)
                let result = try await fetcher.read(query, selfId: selfId, after: after)
                state.merge(result.items)
                state.watermarks[query] = PollPlan.advance(state.watermarks[query], read: result, pollStart: pollStart)
                read = true
            }
        } catch {
            if read { commit() }
            throw error
        }
        state.prune()
        await resolveTeamId()
        lastCheck = now()
        status = .ok(lastCheck: lastCheck)
        showingStorage = false
        refreshStorageStatus()
        pendingApproval = nil
        mayOpenApproval = false
        commit()
        refreshAvatars()
    }

    /// Binds the list to the signed-in Slack user. Another user than the list's owner gets a
    /// fresh list; the old file is set aside first, so it is never overwritten.
    private func adopt(userId: String) async throws {
        if let known = state.selfId, known != userId {
            do {
                if try await stateFile.setAside() != nil { showNotice(Self.setAside) }
            } catch {
                loadProblem = Self.loadFailed
            }
            state = ListState(owner: ConnectionOwner(endpoint: endpoint, userId: userId))
            lastAddressed = nil
            rows = state.rows
            refreshStorageStatus()
            onChange?()
        } else {
            state.owner = ConnectionOwner(endpoint: endpoint, userId: userId)
        }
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
            } catch SlackError.slackAuthorization(let url) {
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
            try? await Task.sleep(for: .seconds(PollPlan.delay(afterFailures: failures)))
        }
    }

    /// Sets the status and tells the UI (also when only `canSignIn` changed).
    private func update(_ new: SourceStatus) {
        status = new
        showingStorage = false
        onChange?()
    }

    private func commit() {
        rows = state.rows
        scheduleSave()
        onChange?()
    }
}

// MARK: Setup and Sign out

extension LiveSource {
    /// The signed-in person's Slack name, once Argo has read it.
    public var selfName: String? { state.selfName }

    /// Sign out from the menu: this endpoint's login is deleted (other endpoints' logins stay),
    /// polling stops, and the browser does not open by itself (only Sign in opens it again). The
    /// list stays as it was.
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
