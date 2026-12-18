import AppKit
import SwiftUI

/// A timing curve shared by SwiftUI and the panel's frame, so the window's height moves with
/// the rows instead of jumping to its new size. Views read Reduce Motion from SwiftUI's
/// `accessibilityReduceMotion` environment value; code outside a view uses `Motion.reduced`.
struct Motion {
    /// The system's Reduce Motion setting, for code outside a view: the model's animations,
    /// which also decide whether the panel glides. It is the setting SwiftUI's
    /// `accessibilityReduceMotion` follows.
    @MainActor static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    let duration: Double
    /// Cubic Bézier control points (x1, y1, x2, y2), as in CSS and `Animation.timingCurve`.
    let x1: Double, y1: Double, x2: Double, y2: Double

    /// Marking a row addressed, undo (ease-out: CSS `ease-out`'s control points).
    static let rowChange = Motion(duration: 0.22, x1: 0, y1: 0, x2: 0.58, y2: 1)
    /// A new message sliding in.
    static let arrival = Motion(duration: 0.35, x1: 0.2, y1: 0.8, x2: 0.2, y2: 1)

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
