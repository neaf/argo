import AppKit
import ArgoCore
import SwiftUI

/// Header drag, in screen points from where the drag started (y up).
@MainActor struct PanelDrag {
    let begin: () -> Void
    let move: (CGSize) -> Void
    let end: () -> Void
}

/// Where the panel sits: docked at launch and on every screen change, moved by a header drag,
/// saved at the end of one (docs/Data files.md "Window position"). The geometry is
/// `WindowRules`; this applies it to the panel and to the height limits of the list and cards.
@MainActor
final class PanelPlacement {
    /// The height limits for the anchor where the panel now sits.
    struct Limits {
        var list: CGFloat
        var card: CGFloat
    }

    private static let anchorKey = "panelAnchor"
    private let panel: ArgoPanel
    /// Nil in fake runs: the anchor then lives only in memory, so a drag never moves the
    /// installed app's window.
    private let defaults: UserDefaults?
    private var unsavedAnchor: NSPoint?
    /// Gets the height limits each time the anchor moves.
    private let onLimits: (Limits) -> Void
    private var dragOrigin: NSPoint?
    private var screenObserver: NSObjectProtocol?

    init(panel: ArgoPanel, defaults: UserDefaults?, onLimits: @escaping (Limits) -> Void) {
        self.panel = panel
        self.defaults = defaults
        self.onLimits = onLimits
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dock() }
        }
    }

    /// Visible frames, the screen with the menu bar first.
    private var screens: [CGRect] { NSScreen.screens.map(\.visibleFrame) }
    private var headerHeight: CGFloat { Theme.headerHeight }

    /// To where the user dragged the header last, or the default on the menu-bar screen.
    func dock() {
        guard let anchor = WindowRules.dock(saved: savedAnchor, screens: screens, width: Theme.width,
                                            headerHeight: headerHeight) else { return }
        place(anchor)
    }

    /// The header drag (y up, screen points from where it started), clamped to the screen
    /// under the pointer.
    func makeDrag() -> PanelDrag {
        PanelDrag(
            begin: { [weak self] in self?.dragOrigin = self?.panel.anchor },
            move: { [weak self] d in
                guard let self, let o = self.dragOrigin else { return }
                let p = NSPoint(x: o.x + d.width, y: o.y + d.height)
                let target = WindowRules.screen(containing: NSEvent.mouseLocation, in: self.screens)
                    ?? WindowRules.screen(containing: o, in: self.screens)
                self.place(target.map {
                    WindowRules.clamp(p, to: $0, width: Theme.width, headerHeight: self.headerHeight)
                } ?? p)
            },
            end: { [weak self] in
                guard let self else { return }
                self.dragOrigin = nil
                self.savedAnchor = self.panel.anchor
            })
    }

    private func place(_ anchor: NSPoint) {
        panel.anchor = anchor
        let visible = WindowRules.screen(containing: anchor, in: screens) ?? screens.first ?? .zero
        onLimits(Limits(list: WindowRules.maxListHeight(anchor: anchor, visible: visible),
                        card: WindowRules.maxCardHeight(anchor: anchor, visible: visible)))
    }

    private var savedAnchor: NSPoint? {
        get {
            guard let defaults else { return unsavedAnchor }
            guard let a = defaults.array(forKey: Self.anchorKey) as? [Double], a.count == 2 else { return nil }
            return NSPoint(x: a[0], y: a[1])
        }
        set {
            guard let defaults else { return unsavedAnchor = newValue }
            if let p = newValue {
                defaults.set([Double(p.x), Double(p.y)], forKey: Self.anchorKey)
            } else {
                defaults.removeObject(forKey: Self.anchorKey)
            }
        }
    }
}
