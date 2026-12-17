import Foundation

/// The logins as a private JSON file, for development builds (docs/Keychain and code signing.md
/// "The private login file"): without an Apple Team ID the Keychain ties an item to the exact
/// build, so every rebuild would prompt. Folder 0700, file 0600 from creation, written through a
/// temporary file and a rename; the permissions are set again on every write.
public struct FileBackend: LoginBackend {
    public let url: URL

    public init(url: URL) { self.url = url }

    public func read() throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func write(_ data: Data) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let temp = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw LoginError.file("write failed")
        }
        guard rename(temp.path, url.path) == 0 else {
            let code = errno
            try? fm.removeItem(at: temp)
            throw LoginError.file("rename failed (\(code))")
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func delete() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
