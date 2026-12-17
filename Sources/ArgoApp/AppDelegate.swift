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
        // No system fade on order in / out: the window leaves and arrives at once.
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)  // one theme: light ink on Slack green
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(anchored(frameRect), display: flag)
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
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
            onUndo?()
            return true
        }
        return super.performKeyEquivalent(with: event)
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
        if let i = args.firstIndex(of: "--render-png"), args.indices.contains(i + 1) {
            RenderCommand.run(into: args[i + 1])
            exit(0)
        }
        // `--fake` never touches the Keychain login or state.json: only LiveSource does.
        let source: ItemSource
        if let fake = FakeSource.fromArguments(args) {
            source = fake
        } else {
            let live = LiveSource()
            live.start()  // polls only with a stored login; signed out it opens the sign-in once by itself
            source = live
        }
        model = AppModel(source: source)
        model.panelDrag = makePanelDrag()
        buildPanel()
        buildStatusItem()
        observeModel()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dock() }
        }
        ToggleBench.fromArguments(args)?.run(window: panel) { [weak self] in self?.toggleWindow() }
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
    /// (the one with the menu bar), as in the prototype. A saved spot on a screen that is gone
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
        let s = NSSize(width: ceil(size.width), height: ceil(size.height))
        let leading = false  // every state hugs the top-right anchor: the bar folds to the right
        guard s.width > 0, s.height > 0, s != panel.frame.size || leading != panel.pinsLeading else { return }
        panel.pinsLeading = leading
        panel.setFrame(NSRect(origin: panel.frame.origin, size: s), display: true)
        panel.invalidateShadow()
    }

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
        let quiet = model.showsPill && n == 0
        if panel.hasShadow == quiet {
            panel.hasShadow = !quiet
        }
        panel.invalidateShadow()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let state = NSMenuItem(title: model.statusSummary, action: nil, keyEquivalent: "")
        state.isEnabled = false
        menu.addItem(state)
        menu.addItem(.separator())
        let show = NSMenuItem(title: panel.isVisible ? "Hide Argo" : "Show Argo",
                              action: #selector(toggleWindow), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        if model.canSignIn {
            let sign = NSMenuItem(title: "Sign in to Slack…", action: #selector(signIn), keyEquivalent: "")
            sign.target = self
            menu.addItem(sign)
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
