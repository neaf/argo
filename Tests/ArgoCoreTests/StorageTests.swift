import Foundation
import Testing
@testable import ArgoCore

@Suite struct StorageTests {
    let owner = ConnectionOwner(endpoint: testEndpoint, userId: "U1")

    func sample() -> ListState {
        var state = ListState(owner: owner)
        state.merge([item(10), dm(20)])
        state.watermarks = [.mentions: Date(timeIntervalSince1970: 100), .dms: Date(timeIntervalSince1970: 200)]
        state.selfName = "Ada Quill"
        return state
    }

    @Test func pathsComeFromOneFolder() {
        let paths = ArgoPaths(folder: URL(fileURLWithPath: "/tmp/argo-paths-test", isDirectory: true))
        #expect(paths.state.lastPathComponent == "state.json")
        #expect(paths.connection.lastPathComponent == "connection.json")
        #expect(paths.devLogin.lastPathComponent == "dev-login.json")
        #expect(paths.avatars.lastPathComponent == "avatars")
        #expect([paths.state, paths.connection, paths.devLogin, paths.avatars]
            .allSatisfy { $0.deletingLastPathComponent().path == "/tmp/argo-paths-test" })
    }

    @Test func roundTripWritesVersion3() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let file = StateFile(url: dir.file("state.json"))
        #expect(await file.load(owner: owner) == .fresh)
        try await file.save(sample())
        #expect(await file.load(owner: owner) == .loaded(sample()))

        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: dir.file("state.json"))) as? [String: Any])
        #expect(object["version"] as? Int == 3)
        #expect(Set(object.keys) == ["version", "owner", "openItems", "addressed", "dmAddressedUpTo", "watermarks", "selfName"])
        #expect(object["owner"] as? NSDictionary == ["endpoint": "https://gw.example/mcp", "userId": "U1"])
        #expect(object["watermarks"] as? NSDictionary == ["mentions": 100, "dms": 200])
    }

    @Test func aListWithoutKnownUserAcceptsTheFirstSignIn() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let file = StateFile(url: dir.file("state.json"))
        var state = sample()
        state.owner?.userId = nil
        try await file.save(state)
        guard case .loaded(let loaded) = await file.load(owner: owner) else { Issue.record("not loaded"); return }
        #expect(loaded.selfId == "U1")
        guard case .loaded(let any) = await file.load(owner: ConnectionOwner(endpoint: testEndpoint)) else {
            Issue.record("not loaded")
            return
        }
        #expect(any.selfId == nil)
    }

    @Test func anotherOwnersFileIsDeleted() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let file = StateFile(url: dir.file("state.json"), now: { Date(timeIntervalSince1970: 77) })
        try await file.save(sample())

        let other = ConnectionOwner(endpoint: URL(string: "https://other-gw.example/mcp")!, userId: "U1")
        #expect(await file.load(owner: other) == .otherOwner(previous: sample().owner))
        #expect(!FileManager.default.fileExists(atPath: dir.file("state.json").path))

        // Another Slack user on the same endpoint: deleted too.
        try await file.save(sample())
        let user = ConnectionOwner(endpoint: testEndpoint, userId: "U9")
        #expect(await file.load(owner: user) == .otherOwner(previous: sample().owner))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path).isEmpty)
    }

    @Test func deleteRemovesTheCurrentFile() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let file = StateFile(url: dir.file("state.json"))
        #expect(await file.delete() == false)
        try await file.save(sample())
        #expect(await file.delete())
        #expect(await file.load(owner: owner) == .fresh)
        // A revoked file (its list was replaced) is not deleted by the old list.
        try await file.save(sample())
        await file.revoke()
        #expect(await file.delete() == false)
        #expect(FileManager.default.fileExists(atPath: dir.file("state.json").path))
    }

    /// Lists an older Argo set aside go at launch; the list and unreadable files stay.
    @Test func oldSetAsideFilesAreRemoved() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let names = ["state.set-aside-77.json", "state.set-aside-77-2.json", "state.json",
                     "state.unreadable-5.json", "connection.json"]
        for name in names { try Data("{}".utf8).write(to: dir.file(name)) }
        #expect(StateFile.removeSetAsideFiles(in: dir.url) == 2)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.url.path).sorted()
        #expect(left == ["connection.json", "state.json", "state.unreadable-5.json"])
        #expect(StateFile.removeSetAsideFiles(in: dir.file("missing")) == 0)
    }

    @Test func unreadableFileIsMovedAsideNotLost() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        try Data("{ not json".utf8).write(to: dir.file("state.json"))
        let file = StateFile(url: dir.file("state.json"), now: { Date(timeIntervalSince1970: 42) })
        #expect(await file.load(owner: owner) == .unreadable(movedTo: dir.file("state.unreadable-42.json")))
        #expect(try Data(contentsOf: dir.file("state.unreadable-42.json")) == Data("{ not json".utf8))
        try await file.save(sample())  // saving works again after the move
    }

    @Test func theFirstFormatIsNoLongerConverted() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let first = Data(#"{"addressed": {"D1:200.000000": 200}, "openItems": [], "selfId": "U1", "watermark": 260}"#.utf8)
        try first.write(to: dir.file("state.json"))
        let file = StateFile(url: dir.file("state.json"), now: { Date(timeIntervalSince1970: 43) })
        #expect(await file.load(owner: owner) == .unreadable(movedTo: dir.file("state.unreadable-43.json")))
    }

    @Test func newerVersionIsLeftUntouchedAndNotOverwritten() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let newer = Data(#"{"version": 4, "somethingNew": [1, 2]}"#.utf8)
        try newer.write(to: dir.file("state.json"))
        let file = StateFile(url: dir.file("state.json"))
        #expect(await file.load(owner: owner) == .newerVersion(4))
        await #expect(throws: StorageError.readOnly) { try await file.save(sample()) }
        #expect(try Data(contentsOf: dir.file("state.json")) == newer)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.url.path)
        #expect(files == ["state.json"])
    }

    @Test func aFailingSaveIsReported() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        try Data().write(to: dir.file("blocked"))
        let file = StateFile(url: dir.file("blocked/state.json"))
        await #expect(throws: StorageError.self) { try await file.save(sample()) }
    }

    @Test func aRevokedFileTakesNoWrites() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let file = StateFile(url: dir.file("state.json"))
        await file.revoke()
        try await file.save(sample())
        #expect(!FileManager.default.fileExists(atPath: dir.file("state.json").path))
    }
}
