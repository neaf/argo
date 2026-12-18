import Foundation

/// One connection's list: polls Slack through the gateway, keeps the list in `state.json`, signs
/// in, and fetches photos. The UI sees it only through `ListSource`.
///
/// Opens the gateway sign-in by itself when signed out (at launch, or when the login stops
/// working), at most once per signed-out episode; after that only the user's Sign in click opens
/// it. Slack's approval page opens from `signIn()` or right after a sign-in.
///
/// The saved list belongs to this endpoint and Slack user: whoami runs on the first poll and
/// after every sign-in. A connection ends when another owner's list is found or the user signs
/// out: its list, `state.json` and photos are deleted (an expired login ends nothing).
///
/// Every task it starts is stored here; `close()` cancels and awaits them all and revokes the
/// state file, so a closed session never writes or calls back.
@MainActor public final class ConnectionSession: ManagedSession {
    public var onChange: (() -> Void)?

    /// The endpoint, and the Slack user once whoami answered or the saved list named one.
    public var owner: ConnectionOwner { state.owner ?? ConnectionOwner(endpoint: endpoint) }

    /// How long a one-time note about the saved list (`unreadable`, `listReplaced`) stays.
    static let noticeDuration: TimeInterval = 300

    private let endpoint: URL
    private let fetcher: ItemFetching
    private let stateFile: StateFile
    private let hasLogin: @Sendable () async -> Bool
    private let whoami: @Sendable () async throws -> (id: String, name: String)
    private let login: @Sendable () async throws -> Void
    private let deleteLogin: @Sendable () async throws -> Void
    /// Deletes the login of another endpoint whose saved list was found here.
    private let deleteOtherLogin: @Sendable (URL) async -> Void
    private let resetConnection: @Sendable () async -> Void
    private let openURL: @Sendable (URL) -> Void
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let avatars: AvatarCache?
    private let readSlackDesktopState: @Sendable () -> Data?
    /// Open the sign-in without a click when signed out (the app: yes; tests opt in).
    private let autoSignIn: Bool

    private var state: ListState
    private var rows: [DisplayRow] = []
    private var status: SourceStatus = .ok(lastCheck: .distantPast)
    private var lastCheck: Date?
    private var lastAddressed: AddressedAction?

    /// Slack desktop's `root-state.json`, read at most once per session (nil: not there).
    private var slackDesktopState: Data?
    private var slackDesktopStateRead = false
    private var avatarFiles: [String: URL] = [:]
    private var avatarFilesRead = false

    // Tasks, each cancelled and awaited by `close()`.
    private var loadTask: Task<Void, Never>?
    private var loginCheck: Task<Void, Never>?
    private var loop: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?
    /// Sign Out's deletes, and the login of another endpoint whose list was found, one after another.
    private var signOutTask: Task<Void, Never>?
    private var avatarTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    /// The one close; later callers wait for it.
    private var closing: Task<Void, Never>?

    /// Bumped per loop and per sign-in: a superseded one never touches the session.
    private var loopID = 0
    private var signInID = 0
    private var closed = false
    /// Whether the vault was asked for this endpoint's login.
    private var loginChecked = false
    /// No usable login for this endpoint: none in the vault, Sign Out, or the gateway said so.
    /// Stays set through a failed sign-in, so `start()` does not poll without a login.
    private var signedOut = false
    private var signInFailed = false
    /// Slack's approval link, held until the user clicks Sign in.
    private var pendingApproval: URL?
    /// The user just signed in, so the first approval link may open without another click.
    private var mayOpenApproval = false
    /// The automatic sign-in already ran in this signed-out episode; reset by a successful sign-in.
    private var autoSignInUsed = false
    /// The next poll asks Slack who is signed in (first poll, and after each sign-in).
    private var needsWhoami = true

    private var pendingSave: ListState?
    /// A problem with the saved list that lasts: it cannot be read, is newer, or a save failed.
    private var loadProblem: UserMessage?
    private var saveProblem: UserMessage?
    /// A one-time note about the saved list and until when it shows.
    private var notice: (message: UserMessage, until: Date)?

    /// The app's session for `gateway`: its login in the shared vault, `state.json` and the
    /// photo folder from `paths`. `home` is where the Slack desktop app keeps its files;
    /// `openURL` opens the sign-in page (the app's opener reports a browser that fails to open).
    public convenience init(gateway: Gateway, paths: ArgoPaths, home: URL,
                            openURL: @escaping @Sendable (URL) -> Void = Gateway.openInBrowser) {
        self.init(gateway: gateway, stateFile: StateFile(url: paths.state), avatarDirectory: paths.avatars,
                  readSlackDesktopState: { SlackDesktop.readRootState(home: home) },
                  openURL: openURL, autoSignIn: true)
    }

    /// The app's wiring over any gateway (tests pass one on a memory vault and a stub transport).
    convenience init(gateway: Gateway, stateFile: StateFile, avatarDirectory: URL?,
                     readSlackDesktopState: @escaping @Sendable () -> Data? = { nil },
                     openURL: @escaping @Sendable (URL) -> Void, autoSignIn: Bool,
                     now: @escaping @Sendable () -> Date = Date.init,
                     sleep: @escaping @Sendable (TimeInterval) async -> Void = ConnectionSession.wait) {
        let reader = SlackReader(tools: gateway.mcp)
        let auth = gateway.auth, mcp = gateway.mcp, vault = gateway.vault, endpoint = gateway.endpoint
        // Photos come from public URLs: plain session, no gateway token.
        let avatars = avatarDirectory.map {
            AvatarCache(directory: $0, lookup: { ids in try await reader.avatars(ids) }, transport: URLSessionTransport())
        }
        self.init(endpoint: endpoint, fetcher: reader, stateFile: stateFile,
                  // Read off the main thread: the vault reads the Keychain or the login file.
                  hasLogin: { (try? await vault.load(endpoint)) != nil },
                  whoami: { try await reader.whoami() },
                  login: { try await auth.login(openBrowser: openURL) },
                  deleteLogin: { try await auth.signOut() },
                  deleteOtherLogin: { try? await vault.delete($0) },
                  resetConnection: { await mcp.reset() },
                  openURL: openURL, avatars: avatars, readSlackDesktopState: readSlackDesktopState,
                  autoSignIn: autoSignIn, now: now, sleep: sleep)
    }

    /// Test seam: any fetcher, state file, login check, identity, login, URL opener, avatar
    /// cache, Slack desktop file, clock and pause. `openURL` and `stateFile` have no default, so a
    /// test that leaves one out does not compile instead of opening a browser or writing the
    /// real data folder.
    init(endpoint: URL, fetcher: ItemFetching, stateFile: StateFile,
         hasLogin: @escaping @Sendable () async -> Bool = { true },
         whoami: @escaping @Sendable () async throws -> (id: String, name: String),
         login: @escaping @Sendable () async throws -> Void,
         deleteLogin: @escaping @Sendable () async throws -> Void = {},
         deleteOtherLogin: @escaping @Sendable (URL) async -> Void = { _ in },
         resetConnection: @escaping @Sendable () async -> Void = {},
         openURL: @escaping @Sendable (URL) -> Void,
         avatars: AvatarCache? = nil,
         readSlackDesktopState: @escaping @Sendable () -> Data? = { nil },
         autoSignIn: Bool = false,
         now: @escaping @Sendable () -> Date = Date.init,
         sleep: @escaping @Sendable (TimeInterval) async -> Void = ConnectionSession.wait) {
        self.endpoint = endpoint
        self.fetcher = fetcher
        self.stateFile = stateFile
        self.hasLogin = hasLogin
        self.whoami = whoami
        self.login = login
        self.deleteLogin = deleteLogin
        self.deleteOtherLogin = deleteOtherLogin
        self.resetConnection = resetConnection
        self.openURL = openURL
        self.avatars = avatars
        self.readSlackDesktopState = readSlackDesktopState
        self.autoSignIn = autoSignIn
        self.now = now
        self.sleep = sleep
        self.state = ListState(owner: ConnectionOwner(endpoint: endpoint))
    }

    /// The poll loop's pause; cancelling the loop ends it.
    nonisolated static func wait(_ seconds: TimeInterval) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private var host: String { endpoint.host ?? endpoint.absoluteString }

    // MARK: ListSource

    public var snapshot: SourceSnapshot {
        SourceSnapshot(rows: rows, status: status, canSignIn: canSignIn, selfName: state.selfName,
                       teamId: state.teamId, lastCheck: lastCheck, photos: avatarFiles.mapValues { .file($0) },
                       problem: problem)
    }

    private var canSignIn: Bool {
        signedOut || status == .signedOut || signInFailed || pendingApproval != nil || signInTask != nil
    }

    /// Lasting problems first, then a one-time note while it lasts.
    private var problem: UserMessage? {
        if let lasting = loadProblem ?? saveProblem { return lasting }
        if let notice, now() < notice.until { return notice.message }
        return nil
    }

    public func markAddressed(_ rowId: DisplayRow.ID) {
        guard !closed, let action = state.markAddressed(rowId) else { return }
        lastAddressed = action
        commit()
    }

    public func undoLastAddressed() {
        guard !closed, let action = lastAddressed else { return }
        lastAddressed = nil
        state.restore(action)
        commit()
    }

    /// The user clicked Sign in. Opens Slack's pending approval page if there is one, otherwise
    /// starts the gateway sign-in; a second click restarts a sign-in still waiting for the browser.
    public func signIn() {
        guard !closed else { return }
        if let url = pendingApproval {
            pendingApproval = nil
            openURL(url)
            update(.error(.consentWaiting))
            return
        }
        beginSignIn()
    }

    /// Sign out from the menu ends the connection: this endpoint's login (other endpoints' logins
    /// stay), the list, `state.json` and the photos are deleted, polling stops, and the browser
    /// does not open by itself (only Sign in opens it again; the next sign-in starts a new list).
    public func signOut() {
        guard !closed else { return }
        stop()
        loginCheck?.cancel()
        loginCheck = nil
        loginChecked = true
        signedOut = true
        signInTask?.cancel()
        signInTask = nil
        signInID += 1
        pendingApproval = nil
        signInFailed = false
        autoSignInUsed = true
        forgetList()
        removePhotos()
        update(.signedOut)
        let previous = signOutTask, deleteLogin = self.deleteLogin
        // A failed delete leaves a login on disk; the next Sign in replaces it.
        signOutTask = Task { [weak self] in
            await previous?.value
            try? await deleteLogin()
            await self?.deleteSavedList()
        }
    }

    /// Deletes `state.json` once a load or save in flight is done, so neither brings the list
    /// back.
    private func deleteSavedList() async {
        await loadTask?.value
        forgetList()
        await deleteStateFile()
    }

    /// Drops the pending save, waits for the one being written, then deletes the file.
    @discardableResult
    private func deleteStateFile() async -> Bool {
        pendingSave = nil
        while let task = saveTask { await task.value }
        return await stateFile.delete()
    }

    /// An empty list for this endpoint, with no Slack user yet.
    private func forgetList() {
        state = ListState(owner: ConnectionOwner(endpoint: endpoint))
        lastAddressed = nil
        rows = state.rows
        notify()
    }

    /// Deletes the photo cache once the photo work in flight is done, so it writes nothing after.
    private func removePhotos() {
        guard let avatars else { return }
        let running = avatarTask
        running?.cancel()
        avatarFiles = [:]
        avatarTask = Task { [weak self] in
            await running?.value
            await avatars.removeAll()
            guard let self, !self.closed, !Task.isCancelled else { return }
            self.avatarTask = nil
            self.notify()
        }
    }

    // MARK: Start, stop, close

    /// Shows the saved list and starts polling if this endpoint has a login (the manager calls it
    /// once; a sign-in calls it again). Signed out, it opens the sign-in once by itself, then
    /// waits for `signIn()`.
    public func start() {
        guard !closed else { return }
        beginLoad()
        loadAvatarFiles()
        guard signInTask == nil else { return }
        guard loginChecked else { return beginLoginCheck() }
        if signedOut { return signInAutomatically() }
        startLoop()
    }

    /// Ends the poll loop (Sign Out, and a sign-in that starts a fresh one).
    private func stop() {
        loop?.cancel()
        loop = nil
    }

    /// For good: cancels and awaits every task, writes the last pending save, then revokes the
    /// state file. Afterwards nothing writes the file or calls `onChange`, so a session that was
    /// replaced never overwrites its successor's list. A second caller (quit while a switch
    /// closes this list) waits for the same close, so neither returns before the last save.
    public func close() async {
        if let closing { return await closing.value }
        closed = true
        onChange = nil
        let task = Task { await self.finishClose() }
        closing = task
        await task.value
    }

    private func finishClose() async {
        let running = [loadTask, loginCheck, loop, signInTask, avatarTask]
        for task in running { task?.cancel() }
        for task in running { await task?.value }
        await signOutTask?.value
        while let task = saveTask { await task.value }
        await stateFile.revoke()
    }

    private func beginLoginCheck() {
        guard loginCheck == nil else { return }
        let hasLogin = self.hasLogin
        loginCheck = Task { [weak self] in
            let signedIn = await hasLogin()
            guard let self, !self.closed, !Task.isCancelled else { return }
            self.loginCheck = nil
            self.loginChecked = true
            if !signedIn {
                self.signedOut = true
                self.update(.signedOut)
            }
            self.start()
        }
    }

    private func startLoop() {
        guard loop == nil else { return }
        loopID += 1
        let id = loopID
        loop = Task { [weak self] in await self?.run(id) }
    }

    // MARK: Sign-in

    /// The once-per-episode automatic sign-in; never while a sign-in is already waiting.
    private func signInAutomatically() {
        guard autoSignIn, !autoSignInUsed, signInTask == nil, !closed else { return }
        autoSignInUsed = true
        beginSignIn()
    }

    private func beginSignIn() {
        loginCheck?.cancel()  // the click decides: the check's answer would undo its status
        loginCheck = nil
        signInTask?.cancel()
        signInID += 1
        let id = signInID
        signInFailed = false
        update(.error(.browserWaiting))
        signInTask = Task { [weak self] in await self?.performSignIn(id) }
    }

    private func performSignIn(_ id: Int) async {
        // A Sign Out just before must finish deleting, or it would refuse this login's save.
        await signOutTask?.value
        do {
            try await login()
        } catch {
            guard id == signInID, !closed else { return }  // superseded, signed out or closed
            signInTask = nil
            signInFailed = true
            update(.error(UserMessage(signInError: error, host: host)))
            return
        }
        guard id == signInID, !closed else { return }
        await resetConnection()  // the new login gets a new MCP session
        guard id == signInID, !closed else { return }
        signInTask = nil
        loginChecked = true
        signedOut = false
        autoSignInUsed = false
        needsWhoami = true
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
    func loadSaved() async {
        beginLoad()
        await loadTask?.value
    }

    private func applyLoad(_ result: StateLoad) {
        guard !closed else { return }
        let fresh = ListState(owner: ConnectionOwner(endpoint: endpoint))
        switch result {
        case .loaded(let saved): state = saved
        case .fresh: state = fresh
        case .otherOwner(let previous):
            // That connection ended: its file is gone, and its photos and its login go too.
            state = fresh
            showNotice(.listReplaced)
            removePhotos()
            if let old = previous?.endpoint, old != endpoint {
                // Chained with Sign Out's deletes, which `close()` awaits.
                let previous = signOutTask, deleteOtherLogin = self.deleteOtherLogin
                signOutTask = Task { await previous?.value; await deleteOtherLogin(old) }
            }
        case .unreadable:
            state = fresh
            showNotice(.unreadable)
        case .newerVersion:
            state = fresh
            loadProblem = .newerVersion
        case .failed:
            state = fresh
            loadProblem = .loadFailed
        }
        rows = state.rows
        notify()
    }

    private func showNotice(_ message: UserMessage) {
        notice = (message, now().addingTimeInterval(Self.noticeDuration))
    }

    /// Hands the newest state to the file; saves run one at a time, the latest wins.
    private func scheduleSave() {
        guard !closed else { return }
        pendingSave = state
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in await self?.drainSaves() }
    }

    /// Also runs after `close()` began, so the last change before a close is written.
    private func drainSaves() async {
        while let next = pendingSave {
            pendingSave = nil
            var problem: UserMessage?
            do {
                try await stateFile.save(next)
            } catch StorageError.readOnly {
                problem = nil  // already shown as `loadProblem`
            } catch {
                problem = .saveFailed
            }
            if problem != saveProblem {
                saveProblem = problem
                notify()
            }
        }
        saveTask = nil
    }

    /// Waits until every save handed over so far is written (tests).
    func flushSaves() async {
        while let task = saveTask { await task.value }
    }

    /// Waits for the login check, a sign-out's delete and a sign-in in flight (tests).
    func settle() async {
        await loginCheck?.value
        await signOutTask?.value
        await signInTask?.value
    }

    // MARK: Polling

    /// Throws `CancellationError` once the session closed or the poll's task was cancelled, so
    /// a poll in flight changes nothing after that.
    private func checkOpen() throws {
        if closed || Task.isCancelled { throw CancellationError() }
    }

    /// One poll now; used by the loop and by tests. Each query reads from its own watermark
    /// (`PollPlan`); a failure keeps what the queries before it read.
    func pollOnce() async throws {
        await loadSaved()
        try checkOpen()
        let pollStart = now()
        if needsWhoami || state.selfId == nil {
            let me = try await whoami()
            try checkOpen()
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
                try checkOpen()
                state.merge(result.items)
                state.watermarks[query] = PollPlan.advance(state.watermarks[query], read: result, pollStart: pollStart)
                read = true
            }
        } catch {
            if read, !closed, !Task.isCancelled { commit() }
            throw error
        }
        state.prune()
        await resolveTeamId()
        try checkOpen()
        let checked = now()
        lastCheck = checked
        status = .ok(lastCheck: checked)
        pendingApproval = nil
        mayOpenApproval = false
        commit()
        refreshAvatars()
    }

    /// Binds the list to the signed-in Slack user. Another user than the list's owner ends that
    /// user's connection: its file and photos are deleted and a fresh list starts. The login
    /// stays: it is the new user's.
    private func adopt(userId: String) async throws {
        guard let known = state.selfId, known != userId else {
            state.owner = ConnectionOwner(endpoint: endpoint, userId: userId)
            return
        }
        let hadFile = await deleteStateFile()
        try checkOpen()
        state = ListState(owner: ConnectionOwner(endpoint: endpoint, userId: userId))
        lastAddressed = nil
        rows = state.rows
        if hadFile { showNotice(.listReplaced) }
        removePhotos()
        notify()
    }

    private func run(_ id: Int) async {
        var failures = 0
        while !Task.isCancelled, !closed {
            do {
                try await pollOnce()
                failures = 0
            } catch {
                guard !Task.isCancelled, !closed, id == loopID else { return }
                if case GatewayError.signedOut? = error as? GatewayError {
                    loop = nil
                    signedOut = true
                    update(.signedOut)
                    signInAutomatically()
                    return
                }
                if case SlackError.slackAuthorization(let url)? = error as? SlackError {
                    // The gateway enabled Slack for this client but Slack wants its own consent.
                    // Retry at the normal pace so the list fills soon after the user approves.
                    failures = 0
                    // Kept so a click on Sign in reopens the page instead of a new sign-in.
                    pendingApproval = url
                    if mayOpenApproval {
                        mayOpenApproval = false
                        openURL(url)
                        update(.error(.consentWaiting))
                    } else {
                        // The message stays as it was while the user is already approving.
                        update(status == .error(.consentWaiting) ? status : .error(.consentNeeded))
                    }
                } else {
                    failures += 1
                    update(.error(UserMessage(pollError: error, host: host)))
                }
            }
            await sleep(PollPlan.delay(afterFailures: failures))
        }
    }

    // MARK: Team id and photos

    /// The team id for `slack://` links, kept in state.json once found. The Slack desktop file is
    /// read once per session, off the main thread, even when it is missing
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

    /// The photos already on disk, read once at the first `start()`.
    private func loadAvatarFiles() {
        guard let avatars, !avatarFilesRead, avatarTask == nil else { return }
        avatarFilesRead = true
        avatarTask = Task { [weak self] in
            let files = await avatars.files()
            guard let self, !self.closed, !Task.isCancelled else { return }
            self.avatarTask = nil
            self.setAvatarFiles(files)
        }
    }

    /// Fetches missing or stale photos in the background, one refresh at a time.
    private func refreshAvatars() {
        guard let avatars, avatarTask == nil, !closed else { return }
        let ids = Self.avatarIds(rows)
        avatarTask = Task { [weak self] in
            let files = await avatars.refresh(ids)
            guard let self, !self.closed, !Task.isCancelled else { return }
            self.avatarTask = nil
            self.setAvatarFiles(files)
        }
    }

    private func setAvatarFiles(_ files: [String: URL]) {
        guard files != avatarFiles else { return }
        avatarFiles = files
        notify()
    }

    // MARK: Changes

    /// Sets the status and tells the UI (also when only `canSignIn` changed).
    private func update(_ new: SourceStatus) {
        status = new
        notify()
    }

    private func commit() {
        rows = state.rows
        scheduleSave()
        notify()
    }

    private func notify() {
        guard !closed else { return }
        onChange?()
    }
}
