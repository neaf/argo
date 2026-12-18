import AppKit

/// Opens the gateway's sign-in page and Slack's approval page in the default browser. When no
/// browser opens, an alert says so and offers the address to copy, so the sign-in does not just
/// wait for its timeout.
enum BrowserOpener {
    /// Callable from any thread: setup's sign-in calls it off the main thread.
    @Sendable static func open(_ url: URL) {
        Task { @MainActor in
            guard !NSWorkspace.shared.open(url) else { return }
            let alert = NSAlert()
            alert.messageText = "Couldn't open your browser"
            alert.informativeText = "Open this address in your browser to go on:\n\(url.absoluteString)"
            alert.addButton(withTitle: "Copy Address")
            alert.addButton(withTitle: "Close")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
    }
}
