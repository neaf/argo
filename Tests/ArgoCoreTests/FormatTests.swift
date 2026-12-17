import Foundation
import Testing
@testable import ArgoCore

/// Pins the files Argo writes today, so a change of format is a decision, not an accident. The
/// fixtures are fictional copies of each file's current shape (see `docs/Data files.md`).
@Suite struct FormatTests {
    @Test func stateVersion2Loads() throws {
        let dir = TempDir()
        defer { dir.remove() }
        let url = dir.file("state.json")
        try fixtureData("state-v2", "json").write(to: url)

        let state = Store(url: url).load()

        var expected = ArgoState()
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
        expected.watermark = Date(timeIntervalSince1970: 1765920100)
        expected.selfId = "UFAKE01"
        expected.selfName = "Ada Quill"
        expected.teamId = "TFAKE01"

        #expect(state == expected)
        #expect(FileManager.default.fileExists(atPath: url.path))  // read in place, not set aside

        try Store(url: url).save(state)
        #expect(Store(url: url).load() == expected)
    }

    @Test func connectionFileShape() throws {
        let dir = TempDir()
        defer { dir.remove() }
        let url = dir.file("connection.json")
        let fixture = try fixtureData("connection", "json")
        try fixture.write(to: url)
        let gateway = Connection.companyGateway(URL(string: "https://mcp-gateway.northwind.example/mcp")!)

        #expect(ConnectionStore(url: url).load() == gateway)

        let written = dir.file("written/connection.json")
        try ConnectionStore(url: written).save(gateway)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: written)) as? NSDictionary
        #expect(object == (try JSONSerialization.jsonObject(with: fixture) as? NSDictionary))
        #expect(object == ["companyGateway": ["_0": "https://mcp-gateway.northwind.example/mcp"]])
    }

    @Test func devLoginFileLoads() throws {
        let dir = TempDir()
        defer { dir.remove() }
        let url = dir.file("Argo/dev-login.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fixtureData("dev-login", "json").write(to: url)

        let loaded = try FileCredentialStore(url: url).load()

        // One login per file; `expiresAt` uses JSONEncoder's default date form (seconds since 2001).
        #expect(loaded == Credentials(clientId: "client-fake-1", redirectURI: "http://127.0.0.1:53682/callback",
                                      tokenEndpoint: URL(string: "https://auth.northwind.example/oauth/token")!,
                                      accessToken: "access-fake", refreshToken: "refresh-fake",
                                      expiresAt: Date(timeIntervalSinceReferenceDate: 787708800),
                                      resource: URL(string: "https://mcp-gateway.northwind.example/mcp")))
    }
}
