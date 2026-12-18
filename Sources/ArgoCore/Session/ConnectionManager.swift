import Foundation

/// The single owner of the current connection: which list runs, setup, and the switch from one
/// to the other.
///
/// - Launch: a saved connection starts its list; none (or an unreadable `connection.json`, kept
///   as it is) starts setup, filled in from a login with no connection.
/// - Change connection: the current list keeps running with its own login while setup signs in
///   a candidate for the new endpoint (its own vault entry). Cancel at any step ends setup,
///   leaves the list as it was and deletes the logins setup made for other endpoints.
/// - Connect: a new owner (another endpoint or Slack user) ends the old connection, so while
///   rows still wait it asks first. Then `connection.json` is written (a failure is shown and the
///   old list goes on), the old list is closed, the new one starts on the candidate gateway (its
///   MCP session carries on), and logins no list uses any more are deleted. The new list finds
///   the old owner's `state.json` and deletes it with the photos (`ConnectionSession`).
@MainActor public final class ConnectionManager {
    /// Builds the list for an endpoint; `candidate` is setup's signed-in gateway, nil at launch.
    public typealias MakeSession = @MainActor (_ endpoint: URL, _ candidate: Gateway?) -> ManagedSession

    public private(set) var session: ManagedSession?
    public private(set) var setup: SetupFlow?
    /// `session` changed: the window shows the new list.
    public var onSessionChange: (() -> Void)?
    /// `setup` began or ended.
    public var onSetupChange: (() -> Void)?

    private let connections: ConnectionFile
    private let vault: LoginVault
    private let makeBackend: @MainActor () -> SetupBackend
    private let makeSession: MakeSession
    private var backend: SetupBackend?
    private var isChange = false
    /// The switch is under way: Cancel waits until it is done.
    private var connecting = false
    private var prefillTask: Task<Void, Never>?
    private var cleanupTask: Task<Void, Never>?
    /// `shutdown()` ran: the app is quitting.
    private var isShutDown = false

    /// `makeBackend` gives each setup run its own candidates, so Cancel drops them all.
    public init(connections: ConnectionFile, vault: LoginVault,
                makeBackend: @escaping @MainActor () -> SetupBackend, makeSession: @escaping MakeSession) {
        self.connections = connections
        self.vault = vault
        self.makeBackend = makeBackend
        self.makeSession = makeSession
    }

    // MARK: Launch and setup

    public func launch() {
        guard !isShutDown, session == nil, setup == nil else { return }
        let saved: Connection?
        do {
            saved = try connections.load()
        } catch {
            // The file stays as it is until setup saves a new connection
            // (docs/Data files.md "Connection").
            return beginSetup(isChange: false, address: "", problem: .message(.connectionUnreadable))
        }
        if let saved {
            // Set up before: the list starts at once; a login that stopped working opens the
            // sign-in by itself.
            use(makeSession(saved.endpoint, nil))
        } else {
            beginSetup(isChange: false, address: "", problem: nil)
        }
    }

    /// The menu's Change Connection…: setup filled in with the current address.
    public func changeConnection() {
        guard !isShutDown, setup == nil, let session else { return }
        beginSetup(isChange: true, address: session.owner.endpoint.absoluteString, problem: nil)
    }

    /// Cancel on the card. Change connection: back to the list as it was. First setup: back to
    /// the address.
    public func cancelSetup() {
        guard let flow = setup, !connecting else { return }
        guard isChange else { return flow.cancel() }
        endSetup()
    }

    /// Next on the result step.
    public func finishSetup() {
        guard let flow = setup, flow.snapshot.stage == .found else { return }
        endSetup()
    }

    private func beginSetup(isChange: Bool, address: String, problem: SetupFlow.Problem?) {
        let backend = makeBackend()
        self.backend = backend
        self.isChange = isChange
        let flow = SetupFlow(backend: backend, connect: { [weak self] endpoint, userId, confirmed in
            guard let self else { return .failed(.connectionNotSaved) }
            return await self.connect(endpoint, userId: userId, confirmed: confirmed)
        }, address: address, isChange: isChange, problem: problem)
        setup = flow
        onSetupChange?()
        guard !isChange else { return }
        // A setup that signed in but did not finish left a login and no readable connection:
        // its address fills the empty field, also under the "can't read" line.
        let vault = self.vault
        prefillTask = Task { [weak flow] in
            guard let endpoint = try? await vault.endpoints().first, !Task.isCancelled else { return }
            flow?.prefill(endpoint)
        }
    }

    /// Ends setup; the flow's step is cancelled and awaited before the logins it made for
    /// endpoints no list uses are deleted.
    private func endSetup() {
        guard let flow = setup else { return }
        setup = nil
        backend = nil
        prefillTask?.cancel()
        prefillTask = nil
        onSetupChange?()
        let keep = session?.owner.endpoint
        // The step stops now, not behind earlier deletes; its logins go once it has stopped.
        let closing = Task { await flow.close() }
        deleteLogins { await closing.value; return flow.signedIn.filter { $0 != keep } }
    }

    // MARK: Quit

    /// For the app's quit: stops setup and the list for good and waits until the list wrote its
    /// last pending save and the login deletes already started are done. Logins of an unfinished
    /// setup stay, so the next setup fills in their address. Afterwards the manager starts
    /// nothing.
    public func shutdown() async {
        guard !isShutDown else { return }
        isShutDown = true
        prefillTask?.cancel()
        prefillTask = nil
        let flow = setup
        setup = nil
        backend = nil
        await flow?.close()
        await session?.close()
        await cleanupTask?.value
    }

    // MARK: Connect

    private func connect(_ endpoint: URL, userId: String?, confirmed: Bool) async -> SetupFlow.ConnectOutcome {
        guard !isShutDown, let flow = setup, !connecting else { return .failed(.connectionNotSaved) }
        if !confirmed, let current = session, !current.snapshot.rows.isEmpty,
           !current.owner.accepts(ConnectionOwner(endpoint: endpoint, userId: userId)) {
            let host = current.owner.endpoint.host ?? current.owner.endpoint.absoluteString
            return .confirmFirst(openCount: current.snapshot.rows.count, oldHost: host)
        }
        connecting = true
        defer { connecting = false }
        do {
            try connections.save(.gateway(endpoint))
        } catch {
            // The old list never stopped; it goes on as it was.
            return .failed(.connectionNotSaved)
        }
        let old = session
        // Closed before the new list reads the state file, so its last save never lands over
        // the new list.
        await old?.close()
        let candidate = await backend?.gateway(endpoint)
        // Quit while the old list closed: no new list starts; the saved connection opens next time.
        guard !isShutDown else { return .failed(.connectionNotSaved) }
        use(makeSession(endpoint, candidate))
        var stale = flow.signedIn.filter { $0 != endpoint }
        if let previous = old?.owner.endpoint, previous != endpoint { stale.insert(previous) }
        let unused = stale
        deleteLogins { unused }
        return .connected
    }

    private func use(_ new: ManagedSession) {
        session = new
        onSessionChange?()
        new.start()
    }

    /// Deletes logins one batch after another. A failed delete leaves an unused login on disk
    /// under its own endpoint; it is never sent anywhere else.
    private func deleteLogins(_ endpoints: @escaping @MainActor () async -> Set<URL>) {
        let previous = cleanupTask, vault = self.vault
        cleanupTask = Task {
            await previous?.value
            for endpoint in await endpoints() { try? await vault.delete(endpoint) }
        }
    }

    /// Waits for the address prefill and the login deletes started so far (tests).
    func settle() async {
        await prefillTask?.value
        await cleanupTask?.value
    }
}
