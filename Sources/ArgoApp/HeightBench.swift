import AppKit
import CoreGraphics
import QuartzCore

/// `--bench-height N` (debug, with `--fake busy`): marks the first row addressed and undoes it,
/// N times, and prints how the panel's height moves while the rows animate, then exits.
/// Silent unless passed. First it marks rows addressed until the rest fit without scrolling, so
/// each removal changes the height, then waits for the toast to leave, so the first removal
/// brings the toast in. Recorded from the action call, for 700 ms:
/// - server: the window's height as the window server has it (polled off the main thread
///   every 1 ms), i.e. what is on screen;
/// - content: every ~4 ms on the main thread, the depth of the lowest visible SwiftUI layer
///   (its presentation, so animations show), i.e. where the drawn window ends;
/// - fits: each size SwiftUI handed to the panel's fit;
/// - toast, strip: with each content sample, how far the toast's and the status strip's top
///   rules sit above the window's bottom edge (window height in the same frame).
/// Per removal / undo it prints the height steps the server saw (a jump is one big step), the
/// largest step, the content-to-window gap (negative: the window cuts the content off) and the
/// toast's and strip's ranges (one value each: they ride with the window's bottom edge);
/// the first cycle (`-v`: every cycle) also prints the traces. Nothing is captured from the
/// screen and no input is synthesized. Launched from a background-priority shell, timers fire
/// only every ~100 ms: lift it with `taskpolicy -B -p <pid>` right after launch.
@MainActor
final class HeightBench {
    static var current: HeightBench?

    private struct Sample { let t: Double; let value: CGFloat }

    private let count: Int
    private let verbose: Bool
    private weak var window: NSWindow?
    private var content: [Sample] = []
    /// Per content sample: the window's height at that moment (its content view's), and the
    /// depths of the two lowest panel-wide rules (the toast's top rule, then the status strip's),
    /// so their distance to the window's bottom edge shows.
    private var rules: [(t: Double, window: CGFloat, toast: CGFloat?, strip: CGFloat?)] = []
    private var fits: [Sample] = []
    private var start = CACurrentMediaTime()

    static func fromArguments(_ args: [String]) -> HeightBench? {
        guard let i = args.firstIndex(of: "--bench-height") else { return nil }
        let n = args.indices.contains(i + 1) ? Int(args[i + 1]) ?? 4 : 4
        return HeightBench(count: max(1, n), verbose: args.contains("-v"))
    }

    private init(count: Int, verbose: Bool) {
        self.count = count
        self.verbose = verbose
    }

    /// The panel's fit got a size from SwiftUI.
    func noteFit(_ size: CGSize) {
        fits.append(Sample(t: (CACurrentMediaTime() - start) * 1000, value: size.height))
    }

    func run(window: NSWindow, model: AppModel) {
        Self.current = self
        self.window = window
        Task { @MainActor in
            // No App Nap: the samples need timers at full rate.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical], reason: "bench-height")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            try? await Task.sleep(for: .seconds(1.5))  // let the first layout settle
            // Leave only rows that fit, so a removal shrinks the window.
            while model.listContentHeight > model.maxListHeight - 140, let first = model.rows.first {
                model.markAddressed(first.id)
                try? await Task.sleep(for: .milliseconds(150))
            }
            try? await Task.sleep(for: .seconds(1))
            while model.toast != nil { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(500))
            let timer = Timer(timeInterval: 1.0 / 240, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            let id = CGWindowID(window.windowNumber)
            var lines: [String] = []
            for cycle in 0..<count {
                for removing in [true, false] {
                    guard let first = model.rows.first else { break }
                    content = []
                    rules = []
                    fits = []
                    let before = window.frame.height
                    start = CACurrentMediaTime()
                    let poll = Task.detached { [start] in Self.poll(id, from: start) }
                    if removing { model.markAddressed(first.id) } else { model.undo() }
                    let (server, drift) = await poll.value
                    lines.append(summary(removing ? "remove" : "undo  ", before: before, server: server,
                                         drift: drift, trace: cycle == 0 || verbose))
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            // The toast leaving on its own, recorded from when it goes.
            while model.toast != nil { try? await Task.sleep(for: .milliseconds(2)) }
            content = []
            rules = []
            fits = []
            let before = window.frame.height
            start = CACurrentMediaTime()
            let (server, drift) = await Task.detached { [start] in Self.poll(id, from: start) }.value
            lines.append(summary("toast out", before: before, server: server, drift: drift, trace: true))
            timer.invalidate()
            print("bench-height n=\(count) reduce-motion \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")
            lines.forEach { print($0) }
            exit(0)
        }
    }

    private func tick() {
        guard let view = window?.contentView else { return }
        let t = (CACurrentMediaTime() - start) * 1000
        let (depth, thin) = Self.contentDepth(view)
        content.append(Sample(t: t, value: depth))
        let lowest = thin.sorted(by: >)
        rules.append((t, view.bounds.height, lowest.count > 1 ? lowest[1] : nil, lowest.first))
    }

    /// The window's height on the window server, each time it changes, for 700 ms.
    /// Also how far the top edge strayed from where it started (pt).
    private nonisolated static func poll(_ id: CGWindowID, from start: CFTimeInterval) -> ([Sample], Double) {
        var out: [Sample] = []
        var top: Double?, drift = 0.0
        while CACurrentMediaTime() - start < 0.7 {
            let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
            if let b = info?[kCGWindowBounds as String] as? [String: Any], let h = b["Height"] as? Double,
               let y = b["Y"] as? Double {
                drift = max(drift, abs(y - (top ?? y)))
                top = top ?? y
                if out.last?.value != CGFloat(h) {
                    out.append(Sample(t: (CACurrentMediaTime() - start) * 1000, value: CGFloat(h)))
                }
            }
            usleep(1000)
        }
        return (out, drift)
    }

    /// Depth from the view's top to the lowest bottom edge of a visible, panel-wide layer, and
    /// the depths of the panel-wide rules (1 pt layers).
    private static func contentDepth(_ view: NSView) -> (CGFloat, [CGFloat]) {
        guard let root = view.layer else { return (0, []) }
        var depth: CGFloat = 0
        var thin: [CGFloat] = []
        func walk(_ layer: CALayer) {
            let p = layer.presentation() ?? layer
            guard !p.isHidden, p.opacity > 0.01 else { return }
            let r = root.convert(p.bounds, from: layer)
            let d = root.isGeometryFlipped ? r.maxY : root.bounds.height - r.minY
            // A view's own layer spans the window, not what is drawn: only SwiftUI's drawing.
            if r.width > root.bounds.width - 8, r.height > 0, "\(type(of: layer))" != "NSViewBackingLayer" {
                depth = max(depth, d)
            }
            // Rules (Theme.rule, 1 pt, panel-wide) outside the list: the toast's and the strip's.
            if r.width > root.bounds.width - 8, r.height > 0, r.height < 1.5,
               !thin.contains(where: { abs($0 - d) < 0.25 }) {
                thin.append(d)
            }
            if let delegate = layer.delegate, "\(type(of: delegate))".contains("ScrollView") { return }
            layer.sublayers?.forEach(walk)
        }
        root.sublayers?.forEach(walk)
        return (depth, thin)
    }

    private func summary(_ label: String, before: CGFloat, server: [Sample], drift: Double,
                         trace: Bool) -> String {
        let heights = [before] + server.map(\.value).drop { $0 == before }
        let steps = zip(heights, heights.dropFirst()).map { abs($1 - $0) }
        // The window on the server at each content sample, minus the drawn content.
        let gaps = content.map { c in (server.last { $0.t <= c.t }?.value ?? before) - c.value }
        // How far the toast's and the strip's top rules sit above the window's bottom edge, both
        // read in the same frame: steady when they ride with the window.
        func above(_ depth: (CGFloat?, CGFloat?) -> CGFloat?) -> [Sample] {
            rules.compactMap { r in depth(r.toast, r.strip).map { Sample(t: r.t, value: r.window - $0) } }
        }
        let toast = above { t, _ in t }, strip = above { _, s in s }
        func range(_ v: [Sample]) -> String {
            String(format: "%.0f…%.0f", v.map(\.value).min() ?? 0, v.map(\.value).max() ?? 0)
        }
        var line = String(format: "%@ %.0f→%.0f: %d steps, max step %.0f pt, top moved %.0f pt, fits %d,"
                          + " window-content gap %.0f…%.0f pt, toast %@ / strip %@ pt above the bottom",
                          label, before, heights.last ?? before, steps.count, steps.max() ?? 0, drift, fits.count,
                          gaps.min() ?? 0, gaps.max() ?? 0, range(toast), range(strip))
        if trace {
            func list(_ v: [Sample]) -> String {
                var shown: [Sample] = []
                for s in v where s.t < 450 && abs((shown.last?.value ?? -1) - s.value) >= 0.5 { shown.append(s) }
                return shown.map { String(format: "%.0f:%.0f", $0.t, $0.value) }.joined(separator: " ")
            }
            line += "\n    server  " + list(server)
            line += "\n    content " + list(content)
            line += "\n    fits    " + list(fits)
            line += "\n    toast   " + list(toast)
            line += "\n    strip   " + list(strip)
        }
        return line
    }
}
