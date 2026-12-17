import Foundation
import Testing
@testable import ArgoCore

/// The stores tests can run without the real keychain, through the protocol.
@Suite struct CredentialStoreTests {
    static func tempFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("argo-login-\(UUID().uuidString)")
    }

    static func stores() -> [any CredentialStore] {
        [MemoryCredentialStore(), FileCredentialStore(url: tempFolder().appendingPathComponent("Argo/dev-login.json"))]
    }

    func mode(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue
    }

    @Test(arguments: stores()) func roundTripReplaceAndDelete(store: any CredentialStore) throws {
        #expect(try store.load() == nil)
        let first = sampleCredentials()
        try store.save(first)
        #expect(try store.load() == first)
        let second = sampleCredentials(access: "access-2", refresh: nil, expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
        try store.save(second)
        #expect(try store.load() == second)
        try store.delete()
        #expect(try store.load() == nil)
        try store.delete()  // deleting nothing is fine
    }

    @Test func fileStoreIsPrivate() throws {
        let root = Self.tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Argo/dev-login.json")
        let store = FileCredentialStore(url: url)
        try store.save(sampleCredentials())
        #expect(try mode(url.deletingLastPathComponent()) == 0o700)
        #expect(try mode(url) == 0o600)

        // Loosened by hand: the next write sets them back.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.deletingLastPathComponent().path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try store.save(sampleCredentials(access: "access-2"))
        #expect(try mode(url.deletingLastPathComponent()) == 0o700)
        #expect(try mode(url) == 0o600)
        #expect(try store.load()?.accessToken == "access-2")
        // No temporary files left behind by the atomic write.
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["dev-login.json"])

        try store.delete()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
