import Foundation
import Testing
@testable import ArgoCore

// MARK: Avatars

func searchUsersResult(_ entries: [Any?]) -> String {
    let outer: [Any] = entries.map { $0 ?? NSNull() }
    return String(decoding: try! JSONSerialization.data(withJSONObject: outer), as: UTF8.self)
}

/// One `slack_search_users` content array in the detailed format (fictional user).
func userContent(_ id: String, pic: String) -> Any {
    let results = "### Result 1 of 1\nName: Mira Holt\nUser ID: \(id)\nTitle: Engineer\nProfile Pic: [Photo](\(pic))\n"
    let inner = String(decoding: try! JSONSerialization.data(withJSONObject: ["results": results]), as: UTF8.self)
    return [["type": "text", "text": inner]]
}

@Suite struct AvatarTests {
    @Test func batchScriptPassesTheWhitelist() throws {
        let js = try CodeMode.batchScript(tool: AvatarLookup.tool, argumentsList: ["U1", "U2"].map(AvatarLookup.arguments))
        #expect(js.contains("Promise.allSettled([codemode.slack_mcp_slack_search_users({"))
        #expect(js.contains(#""keywords":["<@U2>"]"#))
        #expect(throws: GatewayError.self) {
            try CodeMode.batchScript(tool: AvatarLookup.tool, argumentsList: Array(repeating: [:], count: 5))
        }
        #expect(throws: GatewayError.self) {
            try CodeMode.batchScript(tool: "slack_send_message", argumentsList: [[:]])
        }
    }

    @Test func parsesPhotosAndSizesThem() throws {
        let text = searchUsersResult([
            userContent("U1", pic: "https://avatars.slack-edge.com/2026-01-02/123_abc_original.jpg"),
            nil,
            userContent("U3", pic: "https://secure.gravatar.com/avatar/abc.jpg?s=512&d=https%3A%2F%2Fa.slack-edge.com%2Fx.png"),
            userContent("U4", pic: "https://avatars.slack-edge.com/2026-01-02/456_def_512.png"),
        ])
        let found = try AvatarLookup.parse(text, ids: ["U1", "U2", "U3", "U4"])
        #expect(found["U1"] == .some(URL(string: "https://avatars.slack-edge.com/2026-01-02/123_abc_72.jpg")))
        #expect(found["U2"] == .some(nil))
        #expect(found["U3"] == .some(nil))
        #expect(found["U4"] == .some(URL(string: "https://avatars.slack-edge.com/2026-01-02/456_def_72.png")))
        #expect(throws: SlackFormatError.self) { try AvatarLookup.parse("--- TRUNCATED ---", ids: ["U1"]) }
    }

    @Test func clientLooksUpThroughExecute() async throws {
        let tools = StubTools { name, _ in
            if name == "portal_list_servers" { return serverListEnabled }
            return searchUsersResult([userContent("U1", pic: "https://avatars.slack-edge.com/a/1_x_original.png")])
        }
        let found = try await SlackClient(tools: tools).avatarURLs(for: ["U1"])
        #expect(found["U1"]??.lastPathComponent == "1_x_72.png")
        #expect(tools.scripts.allSatisfy { (try? CodeMode.validate($0)) != nil })
    }

    @Test func cacheDownloadsOnceAndRefreshesDaily() async throws {
        let dir = TempDir("argo-avatars")
        defer { dir.remove() }
        let clock = Clock(Date(timeIntervalSince1970: 1_000_000))
        let lookups = Recorder()
        let photo = URL(string: "https://avatars.slack-edge.com/a/1_x_72.jpg")!
        let downloads = StubTransport { request in
            request.url == photo ? (200, [:], Data([1, 2, 3])) : (404, [:], Data())
        }
        let lookup: AvatarCache.Lookup = { ids in
            lookups.add(ids)
            var out: [String: URL?] = [:]
            for id in ids { out[id] = id == "U1" ? .some(photo) : .some(nil) }
            return out
        }
        let cache = AvatarCache(directory: dir.url, lookup: lookup, transport: downloads, now: { clock.now })

        // U00 (system) and B… ids never go to Slack; U9 has no photo; U1 is downloaded.
        let files = await cache.refresh(["U1", "U00", "B12", "U9", "U1"])
        #expect(lookups.batches == [["U1", "U9"]])
        #expect(files.keys.sorted() == ["U1"])
        #expect(try Data(contentsOf: files["U1"]!) == Data([1, 2, 3]))
        #expect(downloads.recorded.count == 1)

        // Within a day: nothing asked, nothing downloaded; a new cache reads the index from disk.
        let again = AvatarCache(directory: dir.url, lookup: lookup, transport: downloads, now: { clock.now })
        #expect(await again.refresh(["U1", "U9"]) == files)
        #expect(lookups.batches.count == 1)

        // A day later: looked up again; same URL, file kept, no download.
        clock.now = clock.now.addingTimeInterval(86_400)
        _ = await again.refresh(["U1"])
        #expect(lookups.batches.count == 2 && downloads.recorded.count == 1)

        // File gone: looked up and downloaded again.
        try FileManager.default.removeItem(at: files["U1"]!)
        #expect(await again.refresh(["U1"]).keys.sorted() == ["U1"])
        #expect(lookups.batches.count == 3 && downloads.recorded.count == 2)
    }

    @Test func cacheBatchesByFourAndCachesNoneOn404() async throws {
        let dir = TempDir("argo-avatars")
        defer { dir.remove() }
        let lookups = Recorder()
        let gone = StubTransport { _ in (404, [:], Data()) }
        let cache = AvatarCache(directory: dir.url, lookup: { ids in
            lookups.add(ids)
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, .some(URL(string: "https://avatars.slack-edge.com/a/\($0)_72.jpg")!)) })
        }, transport: gone)
        let ids = (1...6).map { "U\($0)00X" }
        #expect(await cache.refresh(ids).isEmpty)
        #expect(lookups.batches.map(\.count) == [4, 2])
        _ = await cache.refresh(ids)
        #expect(lookups.batches.count == 2)  // "none" is cached for the day
    }

    @Test func failedLookupIsRetriedNextTime() async throws {
        let dir = TempDir("argo-avatars")
        defer { dir.remove() }
        let lookups = Recorder()
        let cache = AvatarCache(directory: dir.url, lookup: { ids in
            lookups.add(ids)
            throw GatewayError.signedOut
        }, transport: StubTransport { _ in (500, [:], Data()) })
        _ = await cache.refresh(["U1"])
        _ = await cache.refresh(["U1"])
        #expect(lookups.batches.count == 2)
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ date: Date) { value = date }
    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [[String]] = []
    func add(_ ids: [String]) { lock.withLock { list.append(ids) } }
    var batches: [[String]] { lock.withLock { list } }
}

// MARK: Slack desktop links

@Suite struct SlackLinkTests {
    let rootState = Data("""
        { "settings": { "x": 1 },
          "workspaces": { "TAAA111": { "id": "TAAA111", "domain": "acme-north", "name": "Acme North" },
                          "TBBB222": { "id": "TBBB222", "domain": "acme-south" } } }
        """.utf8)

    @Test func picksTheWorkspaceOfThePermalink() {
        #expect(SlackLinks.teamId(fromRootState: rootState, permalinkHost: "acme-south.slack.com") == "TBBB222")
        #expect(SlackLinks.teamId(fromRootState: rootState, permalinkHost: "other.slack.com") == nil)
        let one = Data(#"{"workspaces":{"TCCC333":{"id":"TCCC333","domain":"solo"}}}"#.utf8)
        #expect(SlackLinks.teamId(fromRootState: one, permalinkHost: nil) == "TCCC333")
        #expect(SlackLinks.teamId(fromRootState: Data("nope".utf8), permalinkHost: nil) == nil)
    }

    @Test func buildsAppLinksWithTeamAndThread() {
        let permalink = URL(string: "https://acme-north.slack.com/archives/C1/p100")!
        let reply = Item(channelId: "C1", channelName: "#c", ts: "200.000100", threadTs: "100.000000",
                         kind: .threadMention, authorId: "U2", authorName: "Lars Vane", participants: [],
                         date: Date(), text: "hi", permalink: permalink)
        #expect(SlackLinks.url(for: reply, teamId: "TAAA111", slackAppInstalled: true)?.absoluteString
            == "slack://channel?team=TAAA111&id=C1&message=200.000100&thread_ts=100.000000")
        #expect(SlackLinks.url(for: dm(30), teamId: "TAAA111", slackAppInstalled: true)?.absoluteString
            == "slack://channel?team=TAAA111&id=D1&message=30.000000")
        #expect(SlackLinks.url(for: reply, teamId: nil, slackAppInstalled: true) == permalink)
        #expect(SlackLinks.url(for: reply, teamId: "TAAA111", slackAppInstalled: false) == permalink)
    }
}
