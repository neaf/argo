import AppKit
import ServiceManagement

/// Launch at Login through `SMAppService.mainApp`. Its status costs a round trip to a system
/// service, so it is read off the main thread at launch and after the menu closes, and
/// `enabled` is the last value read (docs/AppKit panel and menu bar.md "Launch at Login status
/// is slow").
@MainActor
final class LoginItem {
    private(set) var enabled = false
    /// Called on the main thread each time a read lands, so an open menu updates its check mark.
    var onChange: ((Bool) -> Void)?
    private var reading: Task<Void, Never>?

    func refresh() {
        reading?.cancel()
        reading = Task { [weak self] in
            let on = await Task.detached { SMAppService.mainApp.status == .enabled }.value
            guard !Task.isCancelled, let self else { return }
            self.reading = nil
            self.land(on)
        }
    }

    /// Registers or unregisters the app; a failure shows an alert.
    func set(_ on: Bool) {
        // A read started before this change would land the old value after it.
        reading?.cancel()
        reading = nil
        let service = SMAppService.mainApp
        guard (service.status == .enabled) != on else { return land(on) }
        do {
            if on { try service.register() } else { try service.unregister() }
            land(service.status == .enabled)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = error.localizedDescription
            NSApp.activate()
            alert.runModal()
        }
    }

    func toggle() { set(SMAppService.mainApp.status != .enabled) }

    private func land(_ on: Bool) {
        enabled = on
        onChange?(on)
    }
}
