import AppKit
import ServiceManagement

/// Launch at Login through `SMAppService.mainApp`. Its status, register and unregister each
/// cost a round trip to a system service, so they run off the main thread, and `enabled` is
/// the last value read (docs/AppKit panel and menu bar.md "Launch at Login status is slow").
/// A fake run's item only keeps the choice in memory and never reaches the service.
@MainActor
final class LoginItem {
    private(set) var enabled = false
    /// Called on the main thread each time a read lands, so an open menu updates its check mark.
    var onChange: ((Bool) -> Void)?
    private let live: Bool
    private var reading: Task<Void, Never>?
    private var changing: Task<Void, Never>?
    private var changeCount = 0

    init(live: Bool) { self.live = live }

    func refresh() {
        guard live else { return land(enabled) }
        // A change under way lands its own value.
        guard changing == nil else { return }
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
        guard live else { return land(on) }
        let previous = changing
        changeCount += 1
        let count = changeCount
        // Changes run one after another, in the order they were made.
        changing = Task { [weak self] in
            await previous?.value
            let result = await Task.detached { () -> Result<Bool, Error> in
                let service = SMAppService.mainApp
                do {
                    if (service.status == .enabled) != on {
                        if on { try service.register() } else { try service.unregister() }
                    }
                    return .success(service.status == .enabled)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            if self.changeCount == count { self.changing = nil }
            switch result {
            case .success(let now): self.land(now)
            case .failure(let error): Self.alert(error)
            }
        }
    }

    /// Flips the last value read; the change itself runs off the main thread.
    func toggle() { set(!enabled) }

    private func land(_ on: Bool) {
        enabled = on
        onChange?(on)
    }

    private static func alert(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Couldn't change Launch at Login"
        alert.informativeText = error.localizedDescription
        NSApp.activate()
        alert.runModal()
    }
}
