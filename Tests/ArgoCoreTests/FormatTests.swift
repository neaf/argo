import Foundation
import Testing
@testable import ArgoCore

/// Pins the file shapes Argo reads and writes, so a change of format is a decision, not an
/// accident. The fixtures are fictional copies of each shape (see `docs/Data files.md`).
@Suite struct FormatTests {
    /// Version 2, the shape before owners and per-query watermarks: it is read once, bound to the
    /// current connection and the Slack user it names, with both queries starting from its single
    /// watermark, then saved as version 3.
    @Test func stateVersion2Loads() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let url = dir.file("state.json")
        try fixtureData("state-v2", "json").write(to: url)
        let endpoint = URL(string: "https://mcp-gateway.northwind.example/mcp")!
        let file = StateFile(url: url)

        let load = await file.load(owner: ConnectionOwner(endpoint: endpoint))

        var expected = ListState(owner: ConnectionOwner(endpoint: endpoint, userId: "UFAKE01"))
        expected.openItems = [
            Item(channelId: "DFAKE01", channelName: nil, ts: "1765910000.000300", threadTs: nil, kind: .dm,
                 authorId: "UFAKE02", authorName: "Maya Okafor", participants: [], participantIds: [],
                 date: Date(timeIntervalSince1970: 1765910000.5), text: "Can you look at the *draft* before noon?",
                 permalink: URL(string: "https://northwind.slack.example/archives/DFAKE01/p1765910000000300")),
            Item(channelId: "CFAKE01", channelName: "#launch", ts: "1765920000.000400", threadTs: "1765919000.000100",
                 kind: .threadMention, authorId: "UFAKE03", authorName: "Leo Brandt", participants: [], participantIds: [],
                 date: Date(timeIntervalSince1970: 1765920000), text: "<@UFAKE01> the numbers are in",
                 permalink: URL(string: "https://northwind.slack.example/archives/CFAKE01/p1765920000000400?thread_ts=1765919000.000100")),
        ]
        expected.addressed = ["CFAKE01:1765900000.000100": Date(timeIntervalSince1970: 1765900000)]
        expected.dmAddressedUpTo = ["DFAKE02": "1765890000.000200"]
        expected.watermarks = [.mentions: Date(timeIntervalSince1970: 1765920100),
                               .dms: Date(timeIntervalSince1970: 1765920100)]
        expected.selfName = "Ada Quill"
        expected.teamId = "TFAKE01"

        #expect(load == .loaded(expected))
        #expect(FileManager.default.fileExists(atPath: url.path))  // read in place, not set aside
        // The same user signing in keeps the list; another user's sign-in would set it aside.
        #expect(await StateFile(url: url).load(owner: ConnectionOwner(endpoint: endpoint, userId: "UFAKE01")) == .loaded(expected))

        try await file.save(expected)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        #expect(object?["version"] as? Int == 3)
        #expect(await file.load(owner: ConnectionOwner(endpoint: endpoint)) == .loaded(expected))
    }

    @Test func connectionFileShape() throws {
        let dir = TempDir()
        defer { dir.remove() }
        let url = dir.file("connection.json")
        let fixture = try fixtureData("connection", "json")
        try fixture.write(to: url)
        let gateway = Connection.gateway(URL(string: "https://mcp-gateway.northwind.example/mcp")!)

        #expect(try ConnectionFile(url: url).load() == gateway)

        let written = dir.file("written/connection.json")
        try ConnectionFile(url: written).save(gateway)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: written)) as? NSDictionary
        #expect(object == (try JSONSerialization.jsonObject(with: fixture) as? NSDictionary))
        #expect(object == ["companyGateway": ["_0": "https://mcp-gateway.northwind.example/mcp"]])
    }

    @Test func connectionFileDamagedIsReportedAndKept() throws {
        let dir = TempDir()
        defer { dir.remove() }
        let url = dir.file("connection.json")
        let damaged = Data(#"{"companyGateway":"#.utf8)
        try damaged.write(to: url)
        #expect(throws: StorageError.self) { try ConnectionFile(url: url).load() }
        #expect(try Data(contentsOf: url) == damaged)
        #expect(try ConnectionFile(url: dir.file("none.json")).load() == nil)
    }

    /// The single-login file older builds wrote. It reads as the one entry for its `resource`;
    /// the keyed shape the vault writes is pinned in `LoginTests`.
    @Test func devLoginFileLoads() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let url = dir.file("Argo/dev-login.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fixtureData("dev-login", "json").write(to: url)

        let vault = LoginVault(backend: FileBackend(url: url))
        let loaded = try await vault.load(URL(string: "https://mcp-gateway.northwind.example/mcp")!)

        #expect(try await vault.endpoints() == [URL(string: "https://mcp-gateway.northwind.example/mcp")!])
        // `expiresAt` uses JSONEncoder's default date form (seconds since 2001).
        #expect(loaded == Credentials(clientId: "client-fake-1", redirectURI: "http://127.0.0.1:53682/callback",
                                      tokenEndpoint: URL(string: "https://auth.northwind.example/oauth/token")!,
                                      accessToken: "access-fake", refreshToken: "refresh-fake",
                                      expiresAt: Date(timeIntervalSinceReferenceDate: 787708800),
                                      resource: URL(string: "https://mcp-gateway.northwind.example/mcp")))
    }
}
