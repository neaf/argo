import AppKit
import ArgoCore
import Observation
import ServiceManagement
import SwiftUI

/// Floating, non-activating panel that hugs its SwiftUI content, docked at a top-right anchor.
final class ArgoPanel: NSPanel {
    /// Top-right corner the panel stays pinned to, in screen coordinates.
    var anchor: NSPoint? { didSet { setFrame(frame, display: true) } }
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
        return NSRect(x: anchor.x - r.width, y: anchor.y - r.height, width: r.width, height: r.height)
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
            live.start()  // polls only with a stored login; signed out it waits for a click on Sign in
            source = live
        }
        model = AppModel(source: source)
        buildPanel()
        buildStatusItem()
        observeModel()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dock() }
        }
    }

    // MARK: Panel

    private func buildPanel() {
        panel = ArgoPanel()
        panel.onUndo = { [weak self] in self?.model.undo() }
        let host = NSHostingView(rootView: ArgoRoot(model: model) { [weak self] size in
            self?.fit(size)
        })
        host.sizingOptions = []
        panel.contentView = host
        dock()
        panel.orderFrontRegardless()
    }

    /// Pin to the top-right of the main screen (the one with the menu bar), as in the prototype.
    private func dock() {
        guard let screen = NSScreen.screens.first else { return }
        let v = screen.visibleFrame
        model.maxListHeight = min(v.height * 0.6, 540)
        panel.anchor = NSPoint(x: v.maxX - 14, y: v.maxY - 12)
    }

    private func fit(_ size: CGSize) {
        let s = NSSize(width: ceil(size.width), height: ceil(size.height))
        guard s.width > 0, s.height > 0, s != panel.frame.size else { return }
        panel.setFrame(NSRect(origin: panel.frame.origin, size: s), display: true)
        panel.invalidateShadow()
    }

    // MARK: Status item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateChrome()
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
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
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
