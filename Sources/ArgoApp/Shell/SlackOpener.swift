import AppKit
import ArgoCore

/// Opening a row in Slack: the desktop app on the message when it is installed and the team id
/// is known, else the https permalink (docs/Slack desktop app.md "The `slack://` link").
enum SlackOpener {
    /// False when the message has no link to open.
    @MainActor @discardableResult
    static func open(_ item: Item, teamId: String?) -> Bool {
        let installed = URL(string: "slack://open").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } != nil
        guard let url = SlackDesktop.url(for: item, teamId: teamId, slackAppInstalled: installed) else { return false }
        return NSWorkspace.shared.open(url)
    }
}
