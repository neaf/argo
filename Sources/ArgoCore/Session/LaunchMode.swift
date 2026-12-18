import Foundation

/// What this process runs as, read from its launch arguments before anything else exists.
/// Only `live` builds the real data folder, the login vault and the gateway; the dev modes
/// never touch them (docs/Data files.md).
public enum LaunchMode: Equatable, Sendable {
    /// The fake list's data set.
    public enum Scenario: String, Equatable, Sendable { case busy, few, empty, signedout }

    /// `--render-png <dir>`: draws the window states offscreen to PNG files and exits.
    case renderPNG(dir: String)
    /// `--login-storage`: prints where this build keeps the login (file or keychain) and exits.
    case loginStorage
    /// `--fake [busy|few|empty|signedout]`: the window on fictional data (busy when the
    /// scenario is missing or unknown).
    case fake(Scenario)
    /// `--fake setup [none]`: setup with scripted answers; `none` finds no address in Claude
    /// Code's config.
    case fakeSetup(found: Bool)
    /// A flag without the value it needs (`--render-png` with no folder): the app prints
    /// `message` and exits with a failure instead of starting the live app.
    case usage(message: String)
    /// The app over the saved connection, or setup when there is none.
    case live

    public static func parse(_ arguments: [String]) -> LaunchMode {
        func after(_ flag: String, _ offset: Int = 1) -> String? {
            guard let i = arguments.firstIndex(of: flag), arguments.indices.contains(i + offset) else { return nil }
            return arguments[i + offset]
        }
        if arguments.contains("--login-storage") { return .loginStorage }
        if arguments.contains("--render-png") {
            guard let dir = after("--render-png"), !dir.hasPrefix("--") else {
                return .usage(message: "usage: Argo --render-png <folder>")
            }
            return .renderPNG(dir: dir)
        }
        if arguments.contains("--fake") {
            if after("--fake") == "setup" { return .fakeSetup(found: after("--fake", 2) != "none") }
            return .fake(after("--fake").flatMap(Scenario.init(rawValue:)) ?? .busy)
        }
        return .live
    }

    /// Only the live app keeps to one process per user: renders, the storage check and fake
    /// runs start beside a running Argo and never signal it.
    public var checksSingleInstance: Bool { self == .live }
}

/// Which of several running Argo processes stays. A running Argo checked when it started, so
/// any other one found now came first, except when two start together: then the one launched
/// earlier stays (the lower process id when both times match or neither is known). When only one
/// of the two times is known, the one with the known time stays: both sides reach the same
/// answer, so exactly one of two processes started together exits.
public enum InstanceRule {
    public struct Instance: Equatable, Sendable {
        public var pid: Int32
        public var launched: Date?
        public init(pid: Int32, launched: Date?) {
            self.pid = pid
            self.launched = launched
        }
    }

    /// The instance this one gives way to, or nil when it stays.
    public static func yields(_ own: Instance, to others: [Instance]) -> Instance? {
        func precedes(_ a: Instance, _ b: Instance) -> Bool {
            switch (a.launched, b.launched) {
            case let (x?, y?): (x, a.pid) < (y, b.pid)
            case (nil, nil): a.pid < b.pid
            case (_?, nil): true
            case (nil, _?): false
            }
        }
        return others.first { $0.pid != own.pid && precedes($0, own) }
    }
}
