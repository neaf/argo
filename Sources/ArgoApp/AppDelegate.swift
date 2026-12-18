import AppKit
import ArgoCore
import Observation

/// The composition root: reads the launch mode first, then builds the connection manager for
/// it, the panel and the menu-bar item. Only the live mode creates the real data folder, the
/// login vault and the gateway, claims the single instance, reaches Launch at Login and saves
/// the window position.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Quit waits this long at most for the list's last save and the started login deletes.
    private static let quitWait: Duration = .seconds(5)

    private var mode = LaunchMode.live
    private var model: AppModel!
    /// Owns the current list and setup; every connection change goes through it.
    private var manager: ConnectionManager!
    private var panel: ArgoPanel!
    private var placement: PanelPlacement!
    private var statusItem: StatusItem!
    private var loginItem: LoginItem!
    private lazy var heightAnimator = PanelHeightAnimator(panel: panel)
    private var quitting: Task<Void, Never>?
    private var quitTimer: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        mode = LaunchMode.parse(ProcessInfo.processInfo.arguments)
        // Before anything is read: a second live Argo only shows the first one's panel.
        if mode.checksSingleInstance,
           !SingleInstance.claim(onShow: { [weak self] in self?.statusItem?.showOpen() }) {
            exit(0)
        }
        switch mode {
        case .loginStorage:
            // Read by `scripts/bundle.sh` to prove the build's login storage; touches nothing.
            print(LoginStorage.kind.rawValue)
            exit(0)
        case .renderPNG(let dir):
            RenderCommand.run(into: dir)
            exit(0)
        case .usage(let message):
            FileHandle.standardError.write(Data((message + "\n").utf8))
            exit(2)
        case .fake(let scenario):
            manager = FakeSetup.manager(scenario: scenario, found: true)
        case .fakeSetup(let found):
            manager = FakeSetup.manager(scenario: nil, found: found)
        case .live:
            manager = liveManager()
        }
        let live = mode == .live
        loginItem = LoginItem(live: live)
        model = AppModel(source: nil)
        model.manager = manager
        model.loginItem = loginItem
        loginItem.refresh()
        manager.onSessionChange = { [weak self] in self?.sessionChanged() }
        manager.onSetupChange = { [weak self] in self?.setupChanged() }
        manager.launch()
        buildPanel(defaults: live ? .standard : nil)
        statusItem = StatusItem(model: model, panel: panel, loginItem: loginItem) { [weak self] in
            self?.manager.changeConnection()
        }
        observeModel()
    }

    // MARK: Quit

    /// Quit waits for the manager's shutdown, so the list's last pending save lands, capped at
    /// `quitWait`.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let manager else { return .terminateNow }
        if quitting != nil { return .terminateLater }
        quitting = Task { [weak self] in
            await manager.shutdown()
            self?.finishQuit()
        }
        quitTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.quitWait)
            guard !Task.isCancelled else { return }
            self?.finishQuit()
        }
        return .terminateLater
    }

    private func finishQuit() {
        guard quitTimer != nil else { return }
        quitTimer?.cancel()
        quitTimer = nil
        if mode != .live { FakeSetup.removeRunFolder() }
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    // MARK: Connection and setup

    /// The real data folder, the shared login vault and the real gateway. Only this mode reads
    /// `~/Library/Application Support/Argo/`, the login or Claude Code's config.
    private func liveManager() -> ConnectionManager {
        let paths = ArgoPaths.live()
        // Lists an older Argo set aside when a connection ended are deleted (docs/Data files.md "State").
        let folder = paths.folder
        Task.detached(priority: .utility) { StateFile.removeSetAsideFiles(in: folder) }
        let vault = LoginStorage.vault(paths: paths)
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ConnectionManager(
            connections: ConnectionFile(url: paths.connection), vault: vault,
            makeBackend: {
                LiveSetupBackend(vault: vault, home: home, transport: URLSessionTransport(), openURL: BrowserOpener.open)
            },
            makeSession: { endpoint, candidate in
                // Polls with the stored login; signed out it opens the sign-in once by itself.
                ConnectionSession(gateway: candidate ?? Gateway(endpoint: endpoint, vault: vault), paths: paths, home: home,
                                  openURL: BrowserOpener.open)
            })
    }

    private func sessionChanged() {
        model.use(manager.session)
        model.connectionHost = manager.session.map { $0.owner.endpoint.host ?? $0.owner.endpoint.absoluteString }
    }

    /// The setup card: at first open, or from Change Connection… (filled in with the address).
    private func setupChanged() {
        guard let flow = manager.setup else { return model.endSetup() }
        // First setup ticks Launch at Login; Change connection starts from the login item's state.
        model.beginSetup(flow, launchAtLogin: flow.snapshot.isChange ? loginItem.enabled : true)
        if panel != nil, !panel.isVisible { panel.orderFrontRegardless() }
    }

    // MARK: Panel

    /// `defaults` nil (fake runs) keeps the window position in memory.
    private func buildPanel(defaults: UserDefaults?) {
        panel = ArgoPanel()
        panel.onUndo = { [weak self] in self?.model.undo() }
        placement = PanelPlacement(panel: panel, defaults: defaults) { [weak self] limits in
            self?.model.maxListHeight = limits.list
            self?.model.maxCardHeight = limits.card
        }
        model.panelDrag = placement.makeDrag()
        let host = FirstMouseHostingView(rootView: ArgoRoot(model: model) { [weak self] size in
            self?.fit(size)
        })
        host.sizingOptions = []
        panel.contentView = host
        // The anchor is set before the panel first shows, so its first frame is already docked.
        placement.dock()
        panel.orderFrontRegardless()
    }

    private func fit(_ size: CGSize) {
        let s = NSSize(width: ceil(size.width), height: ceil(size.height))
        guard s.width > 0, s.height > 0, s != panel.frame.size || heightAnimator.isRunning else { return }
        // Folding into the dimmed bar drops the shadow with the same frame change, not a run
        // loop later, so the window changes in one step.
        updateShadow()
        // A row change, undo or arrival glides with the rows; folding, unfolding and anything
        // under Reduce Motion resize at once.
        heightAnimator.resize(to: s, motion: model.recentHeightMotion)
    }

    private func observeModel() {
        withObservationTracking {
            statusItem.update()
            updateShadow()
        } onChange: { [weak self] in
            // Called before the change lands, from any thread: a one-shot hop to the main actor
            // tracks again once it has (nothing to cancel; a deallocated delegate ends it).
            Task { @MainActor in self?.observeModel() }
        }
    }

    /// The dimmed empty bar sits flat on the desktop; it gets its shadow back when it wakes.
    /// Only a flip changes the shadow.
    private func updateShadow() {
        let flat = model.showsEmptyBar
        if panel.hasShadow == flat { panel.hasShadow = !flat }
    }
}
