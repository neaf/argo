import AppKit
import QuartzCore
import SwiftUI

/// A timing curve shared by SwiftUI and the panel's frame, so the window's height moves with
/// the rows instead of jumping to its new size (user, 2026-12-17).
struct Motion {
    let duration: Double
    /// Cubic Bézier control points (x1, y1, x2, y2), as in CSS and `Animation.timingCurve`.
    let x1: Double, y1: Double, x2: Double, y2: Double

    /// Marking a row addressed, undo (ease-out, the curve of SwiftUI's `.easeOut`).
    static let rowChange = Motion(duration: 0.22, x1: 0, y1: 0, x2: 0.58, y2: 1)
    /// A new message sliding in.
    static let arrival = Motion(duration: 0.35, x1: 0.2, y1: 0.8, x2: 0.2, y2: 1)
    /// The window closing the toast's space, once the toast has faded.
    static let toastOut = Motion(duration: 0.2, x1: 0, y1: 0, x2: 0.58, y2: 1)

    var animation: Animation { .timingCurve(x1, y1, x2, y2, duration: duration) }

    /// Progress (0…1) of the curve at `t` seconds in.
    func value(at t: Double) -> Double {
        let x = min(max(t / duration, 0), 1)
        // Solve bx(s) = x for the curve parameter s (Newton, then bisection), then return by(s).
        let cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx
        let cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by
        func sx(_ s: Double) -> Double { ((ax * s + bx) * s + cx) * s }
        var s = x
        for _ in 0..<8 {
            let d = (3 * ax * s + 2 * bx) * s + cx
            let e = sx(s) - x
            if abs(e) < 1e-6 { return ((ay * s + by) * s + cy) * s }
            if abs(d) < 1e-6 { break }
            s -= e / d
        }
        var lo = 0.0, hi = 1.0
        s = x
        for _ in 0..<30 {
            let e = sx(s) - x
            if abs(e) < 1e-6 { break }
            if e > 0 { hi = s } else { lo = s }
            s = (lo + hi) / 2
        }
        return ((ay * s + by) * s + cy) * s
    }
}

/// Moves the panel's height along a `Motion`, one step per display frame, with the top edge
/// where the panel's anchor pins it. The shadow is redrawn each step.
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
        // Aim at the frame being prepared. SwiftUI draws its frame of the list about one display
        // frame later than this (measured with `--bench-height`), so a shrinking window waits
        // that frame and never cuts off the bottom; a growing one leads it, over clear pixels.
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
