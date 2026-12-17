import AppKit
import ArgoCore
import Observation
import ServiceManagement
import SwiftUI

/// Hands the first click to the content even while Argo isn't the key window, so a drag or a
/// button works at once instead of the first click only focusing the panel.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Floating, non-activating panel that hugs its SwiftUI content, docked at a top-right anchor.
final class ArgoPanel: NSPanel {
    /// Top-right corner of the open window, in screen coordinates (also what is saved).
    var anchor: NSPoint? { didSet { setFrame(frame, display: true) } }
    /// Pin the open window's top-left corner (`Theme.width` left of the anchor) instead of the
    /// top-right one, so the header's mark stays put when it folds into the narrow bar.
    var pinsLeading = true
    var onUndo: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Theme.width, height: 120),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isMovable = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        // A clear, non-opaque window lets the mouse fall through wherever it is transparent: for
        // the frame where folding redraws, the app behind took the pointer (an I-beam flash).
        // Setting this explicitly makes the whole frame Argo's.
        ignoresMouseEvents = false
        // No system fade on order in / out: the window leaves and arrives at once.
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)  // one theme: light ink on Slack green
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(anchored(frameRect), display: flag)
        FoldBench.current?.note("frame \(Int(frame.width))×\(Int(frame.height))")
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(anchored(frameRect), display: displayFlag, animate: animateFlag)
    }

    private func anchored(_ r: NSRect) -> NSRect {
        guard let anchor else { return r }
        let x = pinsLeading ? anchor.x - Theme.width : anchor.x - r.width
        return NSRect(x: x, y: anchor.y - r.height, width: r.width, height: r.height)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        // Argo has no Edit menu (an accessory app shows no menu bar), so the setup field gets
        // its editing keys here: paste, copy, cut, select all, undo.
        if firstResponder is NSText, let action = Self.editAction(mods: mods, key: key) {
            return NSApp.sendAction(action, to: nil, from: self)
        }
        if mods == .command, key == "z" {
            onUndo?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private static func editAction(mods: NSEvent.ModifierFlags, key: String?) -> Selector? {
        switch (mods, key) {
        case (.command, "v"): #selector(NSText.paste(_:))
        case (.command, "c"): #selector(NSText.copy(_:))
        case (.command, "x"): #selector(NSText.cut(_:))
        case (.command, "a"): #selector(NSText.selectAll(_:))
        case (.command, "z"): Selector(("undo:"))
        case ([.command, .shift], "z"): Selector(("redo:"))
        default: nil
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: AppModel!
    private var panel: ArgoPanel!
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = ProcessInfo.processInfo.arguments
        // Read by `scripts/bundle.sh` to prove the build's login storage; touches nothing.
        if args.contains("--login-storage") {
            print(LoginStorage.kind.rawValue)
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-png"), args.indices.contains(i + 1) {
            RenderCommand.run(into: args[i + 1])
            exit(0)
        }
        model = AppModel(source: nil)
        let manager = args.contains("--fake") ? fakeManager(args) : liveManager()
        self.manager = manager
        model.manager = manager
        manager.onSessionChange = { [weak self] in self?.sessionChanged() }
        manager.onSetupChange = { [weak self] in self?.setupChanged() }
        if !args.contains("--fake") {
            model.applyLaunchAtLogin = { [weak self] on in self?.setLaunchAtLogin(on) }
        }
        manager.launch()
        model.panelDrag = makePanelDrag()
        buildPanel()
        buildStatusItem()
        observeModel()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dock() }
        }
        ToggleBench.fromArguments(args)?.run(window: panel) { [weak self] in self?.toggleWindow() }
        HeightBench.fromArguments(args)?.run(window: panel, model: model)
        FoldBench.fromArguments(args)?.run(window: panel, model: model) { [weak self] in self?.togglePanel() }
    }

    // MARK: Connection and setup

    /// Owns the current list and setup; every connection change goes through it.
    private var manager: ConnectionManager!

    /// The real data folder, the shared login vault and the real gateway. Only this mode reads
    /// `~/Library/Application Support/Argo/`, the login or Claude Code's config.
    private func liveManager() -> ConnectionManager {
        let paths = ArgoPaths.live()
        let vault = LoginStorage.vault(paths: paths)
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ConnectionManager(
            connections: ConnectionFile(url: paths.connection), vault: vault,
            makeBackend: {
                LiveSetupBackend(vault: vault, home: home, transport: URLSessionTransport(), openURL: Gateway.openInBrowser)
            },
            makeSession: { endpoint, candidate in
                // Polls with the stored login; signed out it opens the sign-in once by itself.
                ConnectionSession(gateway: candidate ?? Gateway(endpoint: endpoint, vault: vault), paths: paths, home: home)
            })
    }

    /// `--fake [scenario]` and `--fake setup [none]`: fake lists and scripted setup over a
    /// connection file in the temp folder and a login vault in memory. Never touches the real
    /// login, state.json or connection.json.
    private func fakeManager(_ args: [String]) -> ConnectionManager {
        let connections = FakeSetup.connections
        var found = FakeSetup.found
        var scenario = FakeSource.Scenario.few
        if let i = args.firstIndex(of: "--fake"), args.indices.contains(i + 1), args[i + 1] == "setup" {
            if args.indices.contains(i + 2), args[i + 2] == "none" { found = [] }
            try? FileManager.default.removeItem(at: connections.url)
        } else {
            scenario = FakeSource.scenario(fromArguments: args) ?? .busy
            try? connections.save(.companyGateway(FakeSetup.listEndpoint))
        }
        var first = true
        return ConnectionManager(
            connections: connections, vault: LoginVault(backend: MemoryBackend()),
            makeBackend: { [found] in FakeSetup(found: found) },
            makeSession: { [scenario] endpoint, _ in
                // The launch list shows the chosen scenario; a list after setup shows a few rows.
                defer { first = false }
                return FakeSource(scenario: first ? scenario : .few, endpoint: endpoint)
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
        model.beginSetup(flow, launchAtLogin: flow.snapshot.isChange ? launchesAtLogin : true)
        if panel != nil, !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        let service = SMAppService.mainApp
        guard (service.status == .enabled) != on else { return }
        toggleLogin()
    }

    // MARK: Panel

    private func buildPanel() {
        panel = ArgoPanel()
        panel.onUndo = { [weak self] in self?.model.undo() }
        let host = FirstMouseHostingView(rootView: ArgoRoot(model: model) { [weak self] size in
            self?.fit(size)
        })
        host.sizingOptions = []
        panel.contentView = host
        dock()
        panel.orderFrontRegardless()
    }

    /// Pin to where the user dragged the header last, or else to the top-right of the main screen
    /// (the one with the menu bar). A saved spot on a screen that is gone
    /// falls back to the default.
    private func dock() {
        guard let main = NSScreen.screens.first else { return }
        let v = main.visibleFrame
        let fallback = NSPoint(x: v.maxX - 14, y: v.maxY - 12)
        var anchor = fallback
        if let saved = savedAnchor, let screen = screen(containing: saved) {
            anchor = clamp(saved, to: screen)
        }
        place(anchor)
    }

    private func place(_ anchor: NSPoint) {
        panel.anchor = anchor
        let v = (screen(containing: anchor) ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        // The list fits below the header and status strip wherever the panel sits.
        model.maxListHeight = max(160, min(v.height * 0.6, 540, anchor.y - v.minY - 110))
    }

    private func screen(containing p: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.visibleFrame.insetBy(dx: -1, dy: -1).contains(p) }
    }

    /// Keep the whole header bar on the screen's visible area.
    private func clamp(_ p: NSPoint, to screen: NSScreen) -> NSPoint {
        let v = screen.visibleFrame
        return NSPoint(x: min(max(p.x, v.minX + Theme.width), v.maxX),
                       y: min(max(p.y, v.minY + HeaderBar<EmptyView>.height), v.maxY))
    }

    // MARK: Moving the panel by its header

    private static let anchorKey = "panelAnchor"
    private var dragOrigin: NSPoint?

    private var savedAnchor: NSPoint? {
        get {
            guard let a = UserDefaults.standard.array(forKey: Self.anchorKey) as? [Double], a.count == 2
            else { return nil }
            return NSPoint(x: a[0], y: a[1])
        }
        set {
            if let p = newValue {
                UserDefaults.standard.set([Double(p.x), Double(p.y)], forKey: Self.anchorKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.anchorKey)
            }
        }
    }

    private func makePanelDrag() -> PanelDrag {
        PanelDrag(
            begin: { [weak self] in self?.dragOrigin = self?.panel.anchor },
            move: { [weak self] d in
                guard let self, let o = self.dragOrigin else { return }
                let p = NSPoint(x: o.x + d.width, y: o.y + d.height)
                let target = self.screen(containing: NSEvent.mouseLocation) ?? self.screen(containing: o)
                self.place(target.map { self.clamp(p, to: $0) } ?? p)
            },
            end: { [weak self] in
                guard let self else { return }
                self.dragOrigin = nil
                self.savedAnchor = self.panel.anchor
            })
    }

    private func fit(_ size: CGSize) {
        HeightBench.current?.noteFit(size)
        FoldBench.current?.noteFit(size)
        let s = NSSize(width: ceil(size.width), height: ceil(size.height))
        let leading = false  // every state hugs the top-right anchor: the bar folds to the right
        guard s.width > 0, s.height > 0,
              s != panel.frame.size || leading != panel.pinsLeading || heightAnimator.isRunning else { return }
        panel.pinsLeading = leading
        // Folding into the dimmed bar drops the shadow with the same frame change, not a run
        // loop later, so the window changes in one step.
        updateShadow()
        // A row change, undo or arrival glides with the rows; folding,
        // unfolding and anything under Reduce Motion resize at once.
        heightAnimator.resize(to: s, motion: model.recentHeightMotion)
    }

    private lazy var heightAnimator = PanelHeightAnimator(panel: panel)

    // MARK: Status item

    /// Click toggles expanded / collapsed; Cmd-click, Ctrl-click or right-click opens the menu.
    /// The menu is attached only while it opens, so a plain click reaches `statusClicked`.
    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(statusClicked(_:))
            // Act on the press, as the system's own menu-bar items do, not on the release.
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        menu.delegate = self
        updateChrome()
        refreshLaunchAtLogin()
    }

    /// Launch at Login as last read; reading `SMAppService` costs a round trip to a system
    /// service, so it is read off the main thread and never while the menu opens.
    private var launchesAtLogin = false

    private func refreshLaunchAtLogin() {
        Task {
            let on = await Task.detached { SMAppService.mainApp.status == .enabled }.value
            self.launchesAtLogin = on
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        refreshLaunchAtLogin()
    }

    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let mods = event?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        // macOS keeps Cmd+click on menu-bar items for moving them, so Option+click opens the menu.
        if event?.type == .rightMouseDown || !mods.isDisjoint(with: [.option, .control, .command]) {
            statusItem.menu = menu
            sender.performClick(nil)  // opens the menu under the item; returns when it closes
            statusItem.menu = nil
        } else {
            togglePanel()
        }
    }

    private func togglePanel() {
        if !panel.isVisible {
            model.expand()
            panel.orderFrontRegardless()
        } else if model.showsPill {
            model.expand()
        } else {
            model.collapse()
        }
    }

    private func observeModel() {
        withObservationTracking {
            updateChrome()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeModel() }
        }
    }

    private func updateChrome() {
        let n = model.rows.count
        statusItem.button?.image = SightlineImage.make(on: n > 0)
        statusItem.button?.title = n > 0 ? " \(n)" : ""
        statusItem.button?.toolTip = n > 0 ? "Argo: \(n) to address" : "Argo: nothing to address"
        updateShadow()
        panel.invalidateShadow()
    }

    /// The dimmed empty bar sits flat on the desktop; it gets its shadow back when it wakes.
    private func updateShadow() {
        let flat = model.showsEmptyBar
        if panel.hasShadow == flat {
            panel.hasShadow = !flat
            FoldBench.current?.note("shadow \(!flat) at \(Int(panel.frame.width))")
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = action != nil
            menu.addItem(item)
        }
        let inSetup = model.setup != nil
        if let host = model.connectionHost, !inSetup {
            add(model.selfName.map { "\(host), as \($0)" } ?? host, nil)
        }
        add(inSetup ? "Setting up Argo" : model.statusSummary, nil)
        menu.addItem(.separator())
        add(panel.isVisible ? "Hide Argo" : "Show Argo", #selector(toggleWindow))
        if !inSetup {
            add("Show Tips", #selector(showTips))
            if model.canSignIn { add("Sign in to Slack…", #selector(signIn)) }
            menu.addItem(.separator())
            add("Change Connection…", #selector(changeConnection))
            if !model.isSignedOut { add("Sign Out", #selector(signOut)) }
        }
        menu.addItem(.separator())
        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = launchesAtLogin ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Argo", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func toggleWindow() {
        if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
    }

    @objc private func signIn() {
        if !panel.isVisible { panel.orderFrontRegardless() }
        model.signIn()
    }

    @objc private func showTips() {
        model.showTips()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// The current list keeps running until the new connection is found.
    @objc private func changeConnection() {
        manager.changeConnection()
    }

    /// Removes the login; the banner keeps Sign in, and no browser page opens by itself.
    @objc private func signOut() {
        model.signOut()
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
            launchesAtLogin = service.status == .enabled
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = error.localizedDescription
            NSApp.activate()
            alert.runModal()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
