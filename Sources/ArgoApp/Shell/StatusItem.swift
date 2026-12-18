import AppKit
import ArgoCore

/// The menu-bar item: the Sightline mark and the count, a press that toggles the panel, and the
/// menu (docs/AppKit panel and menu bar.md "Menu-bar item"). What a press does is
/// `WindowRules.menuBarAction`.
@MainActor
final class StatusItem: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let model: AppModel
    private let panel: ArgoPanel
    private let loginItem: LoginItem
    private let changeConnection: () -> Void
    /// The menu's Launch at Login item while the menu is open, so a status read that lands
    /// then sets its check mark in place.
    private weak var loginMenuItem: NSMenuItem?

    init(model: AppModel, panel: ArgoPanel, loginItem: LoginItem, changeConnection: @escaping () -> Void) {
        self.model = model
        self.panel = panel
        self.loginItem = loginItem
        self.changeConnection = changeConnection
        super.init()
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(pressed(_:))
            // Act on the press, as the system's own menu-bar items do, not on the release.
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        menu.delegate = self
        loginItem.onChange = { [weak self] on in self?.loginMenuItem?.state = on ? .on : .off }
        update()
    }

    /// The mark, the count and the tooltip for the current list.
    func update() {
        let n = model.rows.count
        item.button?.image = SightlineImage.make(on: n > 0)
        item.button?.title = n > 0 ? " \(n)" : ""
        item.button?.toolTip = n > 0 ? "Argo: \(n) to address" : "Argo: nothing to address"
    }

    /// Shows the panel open, from a hidden, folded or quiet window.
    func showOpen() {
        model.expand()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    @objc private func pressed(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let mods = event?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        let action = WindowRules.menuBarAction(
            rightButton: event?.type == .rightMouseDown, option: mods.contains(.option),
            control: mods.contains(.control), panelVisible: panel.isVisible, folded: model.showsPill)
        switch action {
        case .menu:
            // docs/AppKit panel and menu bar.md "Menu opens on every click".
            item.menu = menu
            sender.performClick(nil)  // opens the menu under the item; returns when it closes
            item.menu = nil
        case .show, .open: showOpen()
        case .fold: model.collapse()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        loginMenuItem = nil
        loginItem.refresh()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        @discardableResult
        func add(_ title: String, _ action: Selector?, key: String = "") -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.target = self
            entry.isEnabled = action != nil
            menu.addItem(entry)
            return entry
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
            add("Change Connection…", #selector(changeConnectionChosen))
            if !model.isSignedOut { add("Sign Out", #selector(signOut)) }
        }
        menu.addItem(.separator())
        let login = add("Launch at Login", #selector(toggleLogin))
        login.state = loginItem.enabled ? .on : .off
        loginMenuItem = login
        menu.addItem(.separator())
        add("Quit Argo", #selector(quit), key: "q")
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
    @objc private func changeConnectionChosen() { changeConnection() }

    /// Ends the connection: the login, the list and its photos go; the banner keeps Sign in, and
    /// no browser page opens by itself. With rows waiting it asks first; Cancel keeps everything.
    @objc private func signOut() {
        let count = model.rows.count
        if count > 0, !Self.confirmSignOut(count: count, host: model.connectionHost) { return }
        model.signOut()
    }

    /// The same question as setup's "Start a new list?" step, for Sign Out.
    private static func confirmSignOut(count: Int, host: String?) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Sign out and delete your list?"
        alert.informativeText = "Your list\(host.map { " from \($0)" } ?? "") has \(count) \(count == 1 ? "item" : "items") "
            + "waiting. Signing out deletes it; the next sign-in starts a new list."
        alert.addButton(withTitle: "Sign Out")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func toggleLogin() { loginItem.toggle() }

    @objc private func quit() { NSApp.terminate(nil) }
}
