import AppKit
import CoreGraphics
import QuartzCore

/// `--bench-fold` (debug, with `--fake empty` or `--fake few`): unfolds and folds the panel
/// through the header / folded-bar click path (`model.expand` / `model.collapse`) and then
/// through the menu-bar item's toggle, and prints how the panel's frame moved, then exits.
/// `--bench-fold last` (with `--fake few`) then addresses every row and records the last one
/// leaving, folding and unfolding during its Undo hint, and folding after the hint.
/// Silent unless passed. Per step, for 500 ms from the call:
/// - server: the window's frame on the window server (polled off the main thread every 1 ms),
///   as `t:x,width×height` each time it changes; the right edge is printed once if it moved;
/// - app: each size SwiftUI handed to the panel's fit, each frame set and each shadow change.
/// Runs in under 5 s, before `--fake empty`'s first arrival. Nothing is captured from the
/// screen and no input is synthesized. Lift a background-priority shell's timers with
/// `taskpolicy -B -p <pid>` right after launch.
@MainActor
final class FoldBench {
    static var current: FoldBench?

    private struct Frame: Equatable { let x, y, w, h: Double }
    private var events: [(t: Double, what: String)] = []
    /// Every ~4 ms: the window's width (AppKit) and the drawn content's left and right edges
    /// (presentation layers, so animations show), in window points.
    private var drawn: [(t: Double, w: CGFloat, lo: CGFloat, hi: CGFloat, rects: String)] = []
    private weak var window: NSWindow?
    private var start = CACurrentMediaTime()

    static func fromArguments(_ args: [String]) -> FoldBench? {
        guard let i = args.firstIndex(of: "--bench-fold") else { return nil }
        let last = args.indices.contains(i + 1) && args[i + 1] == "last"
        return FoldBench(verbose: args.contains("-v"), lastRow: last)
    }

    private let verbose: Bool
    private let lastRow: Bool
    private init(verbose: Bool, lastRow: Bool) {
        self.verbose = verbose
        self.lastRow = lastRow
    }

    /// The panel's fit got a size from SwiftUI.
    func noteFit(_ size: CGSize) {
        events.append(((CACurrentMediaTime() - start) * 1000, String(format: "fit %.0f×%.0f", size.width, size.height)))
    }

    /// Something else that changes how the panel looks (its shadow, a frame set).
    func note(_ event: String) {
        events.append(((CACurrentMediaTime() - start) * 1000, event))
    }

    func run(window: NSWindow, model: AppModel, toggle: @escaping () -> Void) {
        Self.current = self
        self.window = window
        let timer = Timer(timeInterval: 1.0 / 240, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        Task { @MainActor in
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical], reason: "bench-fold")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            try? await Task.sleep(for: .seconds(1))  // let the first layout settle
            let id = CGWindowID(window.windowNumber)
            var lines: [String] = []
            @MainActor func record(_ label: String, _ action: () -> Void) async {
                events = []
                drawn = []
                let before = Self.frame(id)
                start = CACurrentMediaTime()
                let poll = Task.detached { [start] in Self.poll(id, from: start) }
                action()
                let server = await poll.value
                lines.append(summary(label, before: before, server: server))
                try? await Task.sleep(for: .milliseconds(300))
            }
            await record("click unfold ") { model.expand() }
            await record("click fold   ") { model.collapse() }
            await record("toggle unfold", toggle)
            await record("toggle fold  ", toggle)
            if lastRow, !model.rows.isEmpty {
                // Open, address every row; the last one leaves the empty note with its Undo hint.
                model.expand()
                try? await Task.sleep(for: .milliseconds(300))
                while model.rows.count > 1, let first = model.rows.first {
                    model.markAddressed(first.id)
                    try? await Task.sleep(for: .milliseconds(150))
                }
                if let last = model.rows.first { await record("last row     ") { model.markAddressed(last.id) } }
                await record("fold in hint ") { model.collapse() }
                await record("unfold       ") { model.expand() }
                // The hint leaves on its own while the empty note is open: the window stays open.
                while model.toast != nil { try? await Task.sleep(for: .milliseconds(2)) }
                await record("fold         ") { model.collapse() }
            }
            print("bench-fold rows \(model.rows.count)")
            lines.forEach { print($0) }
            exit(0)
        }
    }

    private func tick() {
        guard let view = window?.contentView, let root = view.layer else { return }
        var lo = CGFloat.infinity, hi = -CGFloat.infinity
        var rects: [String] = []
        func walk(_ layer: CALayer) {
            let p = layer.presentation() ?? layer
            guard !p.isHidden, p.opacity > 0.01 else { return }
            let r = root.convert(p.bounds, from: layer)
            if r.width > 0, r.height > 0, "\(type(of: layer))" != "NSViewBackingLayer" {
                lo = min(lo, r.minX)
                hi = max(hi, r.maxX)
                rects.append(String(format: "%.0f+%.0f", r.minX, r.width))
            }
            layer.sublayers?.forEach(walk)
        }
        root.sublayers?.forEach(walk)
        let t = (CACurrentMediaTime() - start) * 1000
        let sample = (t: t, w: view.bounds.width, lo: lo.isFinite ? lo : -1, hi: hi.isFinite ? hi : -1,
                      rects: rects.joined(separator: " "))
        if let last = drawn.last, last.w == sample.w, last.rects == sample.rects { return }
        drawn.append(sample)
    }

    private nonisolated static func frame(_ id: CGWindowID) -> Frame? {
        let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
        guard let b = info?[kCGWindowBounds as String] as? [String: Any],
              let x = b["X"] as? Double, let y = b["Y"] as? Double,
              let w = b["Width"] as? Double, let h = b["Height"] as? Double else { return nil }
        return Frame(x: x, y: y, w: w, h: h)
    }

    /// The window's frame on the window server each time it changes, for 500 ms.
    private nonisolated static func poll(_ id: CGWindowID, from start: CFTimeInterval) -> [(Double, Frame)] {
        var out: [(Double, Frame)] = []
        while CACurrentMediaTime() - start < 0.5 {
            if let f = frame(id), out.last?.1 != f { out.append(((CACurrentMediaTime() - start) * 1000, f)) }
            usleep(1000)
        }
        return out
    }

    private func summary(_ label: String, before: Frame?, server: [(Double, Frame)]) -> String {
        let changes = server.filter { $0.1 != before }
        let rights = Set(([before].compactMap { $0 } + server.map(\.1)).map { $0.x + $0.w })
        let tops = Set(([before].compactMap { $0 } + server.map(\.1)).map(\.y))
        func f(_ fr: Frame) -> String { String(format: "%.0f,%.0f×%.0f", fr.x, fr.w, fr.h) }
        var line = "\(label) \(before.map(f) ?? "?") → \(changes.last.map { f($0.1) } ?? "same"):"
            + " \(changes.count) frame changes"
            + (rights.count > 1 ? ", right edge moved \(rights.sorted())" : ", right edge fixed")
            + (tops.count > 1 ? ", top moved \(tops.sorted())" : "")
        line += "\n    server " + changes.map { String(format: "%.0f:", $0.0) + f($0.1) }.joined(separator: " ")
        line += "\n    app    " + events.map { String(format: "%.0f:", $0.t) + $0.what }.joined(separator: ", ")
        line += "\n    drawn  " + drawn.filter { $0.t < 500 }
            .map { String(format: "%.0f:w%.0f[%.0f…%.0f]", $0.t, $0.w, $0.lo, $0.hi) }.joined(separator: " ")
        if verbose {
            for d in drawn where d.t < 500 { line += String(format: "\n      %.0f w%.0f ", d.t, d.w) + d.rects }
        }
        return line
    }
}
