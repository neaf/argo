import AppKit
import QuartzCore

/// Moves the panel's height along a `Motion`, one step per display frame on the main thread,
/// with the top edge where the panel's anchor pins it. The shadow is redrawn each step, since
/// the window's outline changes with it (docs/SwiftUI rendering.md "Panel height glide").
@MainActor
final class PanelHeightAnimator: NSObject {
    private weak var panel: NSWindow?
    private var link: CADisplayLink?
    private var motion: Motion?
    private var from: CGFloat = 0
    private var to: CGFloat = 0
    private var start: CFTimeInterval = 0

    init(panel: NSWindow) { self.panel = panel }

    var isRunning: Bool { link != nil }

    /// Sets the panel's size: at once without a motion, else the height glides from where it
    /// is now (also mid-way through an earlier glide).
    func resize(to size: NSSize, motion: Motion?) {
        guard let panel else { return }
        let current = panel.frame.size
        guard let motion, panel.isVisible, size.width == current.width, size.height != current.height else {
            stop()
            set(size)
            return
        }
        self.motion = motion
        from = current.height
        to = size.height
        start = CACurrentMediaTime()
        if link == nil, let view = panel.contentView {
            let link = view.displayLink(target: self, selector: #selector(step))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    private func stop() {
        link?.invalidate()
        link = nil
        motion = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let panel, let motion else { return stop() }
        // Aim at the frame being prepared; a shrinking window waits one display frame so the
        // bottom rows are never cut (docs/SwiftUI rendering.md "The list draws a frame late").
        let t = link.targetTimestamp - start
        let lag = to < from ? max(link.targetTimestamp - link.timestamp, 1.0 / 120) : 0
        let h = from + (to - from) * motion.value(at: t - lag)
        let done = t - lag >= motion.duration
        set(NSSize(width: panel.frame.width, height: (done ? to : h).rounded()))
        if done { stop() }
    }

    private func set(_ size: NSSize) {
        guard let panel, size != panel.frame.size else { return }
        panel.setFrame(NSRect(origin: panel.frame.origin, size: size), display: true)
        panel.invalidateShadow()
    }
}
