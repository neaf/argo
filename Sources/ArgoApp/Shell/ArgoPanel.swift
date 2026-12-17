import AppKit
import ArgoCore
import SwiftUI

/// Hands the first click to the content even while Argo isn't the key window, so a drag or a
/// button works at once instead of the first click only focusing the panel.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Floating, non-activating panel that hugs its SwiftUI content with its top-right corner on
/// `anchor` (docs/AppKit panel and menu bar.md "Panel setup").
final class ArgoPanel: NSPanel {
    /// Top-right corner of the window, in screen coordinates (also what is saved).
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
        // docs/AppKit panel and menu bar.md "Pointer falls through the window".
        ignoresMouseEvents = false
        // docs/AppKit panel and menu bar.md "Slow hide".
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
        return WindowRules.frame(size: r.size, anchor: anchor)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        // docs/AppKit panel and menu bar.md "No Edit menu".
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
