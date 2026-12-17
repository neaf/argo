import AppKit
import CoreGraphics
import QuartzCore

/// `--bench-toggle N` (debug, best with `--fake busy`): hides and shows the panel N times
/// through the menu's Hide Argo / Show Argo action, then prints one summary line and exits.
/// Silent unless passed. Per toggle, from the action call (ms, median/p90):
/// - call: the action returned (AppKit done with orderOut / orderFront);
/// - listed: the window server lists the panel on screen (show) or off screen (hide);
/// - settled: the window server's alpha for it is final (fully opaque, or gone), so any
///   fade the system plays is over.
/// The window server is polled off the main thread every 1 ms; nothing is captured.
@MainActor
final class ToggleBench {
    private struct Sample {
        var call = Double.nan
        var listed = Double.nan
        var settled = Double.nan
    }

    private let count: Int

    static func fromArguments(_ args: [String]) -> ToggleBench? {
        guard let i = args.firstIndex(of: "--bench-toggle") else { return nil }
        let n = args.indices.contains(i + 1) ? Int(args[i + 1]) ?? 20 : 20
        return ToggleBench(count: max(2, n))
    }

    private init(count: Int) { self.count = count }

    func run(window: NSWindow, toggle: @escaping () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))  // let the first layout settle
            var hides: [Sample] = [], shows: [Sample] = []
            for _ in 0..<count {
                let showing = !window.isVisible
                let id = CGWindowID(window.windowNumber)
                let start = CACurrentMediaTime()
                let watch = Task.detached { Self.watch(id, toVisible: showing, from: start) }
                toggle()
                var s = Sample()
                s.call = (CACurrentMediaTime() - start) * 1000
                let (listed, settled) = await watch.value
                s.listed = listed
                s.settled = settled
                if showing { shows.append(s) } else { hides.append(s) }
                try? await Task.sleep(for: .milliseconds(300))
            }
            print("bench-toggle n=\(count) load \(Self.load()) ms median/p90:"
                  + " hide \(Self.line(hides)) | show \(Self.line(shows))")
            exit(0)
        }
    }

    /// Polls the window server until the window reaches its final state, or 1.5 s pass.
    private nonisolated static func watch(_ id: CGWindowID, toVisible: Bool,
                                          from start: CFTimeInterval) -> (Double, Double) {
        var listed = Double.nan
        while CACurrentMediaTime() - start < 1.5 {
            let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
            let onScreen = (info?[kCGWindowIsOnscreen as String] as? Bool) ?? false
            let alpha = (info?[kCGWindowAlpha as String] as? Double) ?? 0
            let t = (CACurrentMediaTime() - start) * 1000
            if listed.isNaN, onScreen == toVisible { listed = t }
            if toVisible ? (onScreen && alpha >= 0.999) : (!onScreen || alpha <= 0.001) {
                return (listed.isNaN ? t : listed, t)
            }
            usleep(1000)
        }
        return (listed, .nan)
    }

    private static func line(_ v: [Sample]) -> String {
        "call \(stat(v.map(\.call))) listed \(stat(v.map(\.listed))) settled \(stat(v.map(\.settled)))"
    }

    private static func stat(_ v: [Double]) -> String {
        let s = v.filter { !$0.isNaN }.sorted()
        guard !s.isEmpty else { return "n/a" }
        let med = s[s.count / 2], p90 = s[min(s.count - 1, Int(Double(s.count) * 0.9))]
        let missing = v.count - s.count
        return String(format: "%.1f/%.1f", med, p90) + (missing > 0 ? " (\(missing) timed out)" : "")
    }

    private static func load() -> String {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) == 3 ? String(format: "%.1f", l[0]) : "?"
    }
}
