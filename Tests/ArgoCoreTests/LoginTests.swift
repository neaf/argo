import Foundation
import Testing
@testable import ArgoCore

private let endpointA = URL(string: "https://gw-a.example/mcp")!
private let endpointB = URL(string: "https://gw-b.example/mcp")!

/// The vault over the backends tests can run: memory and the private file (never the Keychain).
@Suite struct LoginTests {
    static func backends() -> [any LoginBackend] {
        [MemoryBackend(), FileBackend(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("argo-login-\(UUID().uuidString)/Argo/dev-login.json"))]
    }

    func mode(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue
    }

    @Test(arguments: backends()) func roundTripReplaceAndDelete(backend: any LoginBackend) async throws {
        defer { if let file = backend as? FileBackend { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) } }
        let vault = LoginVault(backend: backend)
        #expect(try await vault.load(endpointA) == nil)
        let first = sampleCredentials(resource: endpointA)
        try await vault.save(first)
        #expect(try await vault.load(endpointA) == first)
        let second = sampleCredentials(access: "access-2", refresh: nil, expiresAt: Date(timeIntervalSince1970: 1_800_000_000),
                                       resource: endpointA)
        try await vault.save(second)
        #expect(try await vault.load(endpointA) == second)
        try await vault.delete(endpointA)
        #expect(try await vault.load(endpointA) == nil)
        #expect(try backend.read() == nil)  // the last login gone: nothing stays stored
        try await vault.delete(endpointA)  // deleting nothing is fine
    }

    @Test func loginsAreKeyedByEndpoint() async throws {
        let a = sampleCredentials(access: "token-a", resource: endpointA)
        let b = sampleCredentials(access: "token-b", resource: endpointB)
        let vault = try await memoryVault(a)
        try await vault.save(b)
        #expect(try await vault.load(endpointA) == a)  // saving B keeps A
        #expect(try await vault.load(endpointB) == b)
        #expect(try await vault.endpoints() == [endpointA, endpointB])
        try await vault.delete(endpointB)
        #expect(try await vault.load(endpointA) == a)
        #expect(try await vault.load(URL(string: "https://gw-a.example/other")!) == nil)
    }

    @Test func aLoginWithoutItsEndpointIsRefused() async throws {
        var login = sampleCredentials()
        login.resource = nil
        await #expect(throws: LoginError.noEndpoint) { try await memoryVault().save(login) }
    }

    @Test func deleteStopsAnOlderSave() async throws {
        let vault = try await memoryVault()
        let before = await vault.generation(endpointA)
        try await vault.delete(endpointA)
        #expect(try await vault.save(sampleCredentials(resource: endpointA), ifGeneration: before) == false)
        #expect(try await vault.load(endpointA) == nil)
        #expect(try await vault.save(sampleCredentials(resource: endpointA), ifGeneration: vault.generation(endpointA)))
        #expect(try await vault.load(endpointA) != nil)
    }

    /// The single-login blob older builds wrote reads as one entry; saving another endpoint
    /// rewrites it as the keyed blob and keeps that entry.
    @Test func singleLoginBlobReadsAsOneEntry() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let url = dir.file("Argo/dev-login.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fixtureData("dev-login", "json").write(to: url)
        let vault = LoginVault(backend: FileBackend(url: url))
        let fixtureEndpoint = URL(string: "https://mcp-gateway.northwind.example/mcp")!
        let old = try #require(try await vault.load(fixtureEndpoint))

        try await vault.save(sampleCredentials(resource: endpointA))

        #expect(try await vault.load(fixtureEndpoint) == old)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        #expect(object?["version"] as? Int == 1)
        #expect((object?["logins"] as? [String: Any])?.keys.sorted() == [endpointA.absoluteString, fixtureEndpoint.absoluteString])
    }

    @Test func oldLoginWithoutEndpointIsNotUsed() async throws {
        var legacy = sampleCredentials()
        legacy.resource = nil
        let backend = MemoryBackend()
        try backend.write(JSONEncoder().encode(legacy))
        let vault = LoginVault(backend: backend)
        #expect(try await vault.endpoints().isEmpty)
        #expect(try await vault.load(testEndpoint) == nil)
    }

    @Test func damagedOrNewerBlobs() async throws {
        let damaged = MemoryBackend()
        try damaged.write(Data("{not json".utf8))
        await #expect(throws: LoginError.unreadable) { try await LoginVault(backend: damaged).load(endpointA) }
        try await LoginVault(backend: damaged).save(sampleCredentials(resource: endpointA))  // a new sign-in replaces it
        #expect(try await LoginVault(backend: damaged).load(endpointA) != nil)

        let newer = MemoryBackend()
        let blob = Data(#"{"version":2,"logins":{}}"#.utf8)
        try newer.write(blob)
        await #expect(throws: LoginError.newerVersion(2)) { try await LoginVault(backend: newer).load(endpointA) }
        await #expect(throws: LoginError.newerVersion(2)) {
            try await LoginVault(backend: newer).save(sampleCredentials(resource: endpointA))
        }
        #expect(try newer.read() == blob)  // left as it is
    }

    /// Sign Out on a damaged blob clears it instead of failing.
    @Test func deleteClearsADamagedBlob() async throws {
        let damaged = MemoryBackend()
        try damaged.write(Data("{not json".utf8))
        let vault = LoginVault(backend: damaged)
        try await vault.delete(endpointA)
        #expect(try damaged.read() == nil)
        #expect(try await vault.endpoints().isEmpty)
    }

    @Test func fileIsPrivate() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let url = dir.file("Argo/dev-login.json")
        let vault = LoginVault(backend: FileBackend(url: url))
        try await vault.save(sampleCredentials())
        #expect(try mode(url.deletingLastPathComponent()) == 0o700)
        #expect(try mode(url) == 0o600)

        // Loosened by hand: the next write sets them back.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.deletingLastPathComponent().path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try await vault.save(sampleCredentials(access: "access-2"))
        #expect(try mode(url.deletingLastPathComponent()) == 0o700)
        #expect(try mode(url) == 0o600)
        #expect(try await vault.load(testEndpoint)?.accessToken == "access-2")
        // No temporary files left behind by the atomic write.
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["dev-login.json"])

        try await vault.delete(testEndpoint)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
