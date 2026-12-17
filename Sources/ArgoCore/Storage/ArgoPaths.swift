import Foundation

/// Every file Argo keeps, built from one folder (docs/Data files.md). Only the composition roots
/// (the app's live mode and `argo-probe`) call `live()`; everything else takes its paths from a
/// value, so tests point the whole set at a temp folder.
public struct ArgoPaths: Sendable, Equatable {
    public var folder: URL
    public var state: URL
    public var connection: URL
    public var devLogin: URL
    public var avatars: URL

    public init(folder: URL) {
        self.folder = folder
        state = folder.appendingPathComponent("state.json")
        connection = folder.appendingPathComponent("connection.json")
        devLogin = folder.appendingPathComponent("dev-login.json")
        avatars = folder.appendingPathComponent("avatars", isDirectory: true)
    }

    /// `~/Library/Application Support/Argo/`.
    public static func live() -> ArgoPaths {
        ArgoPaths(folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Argo", isDirectory: true))
    }
}
