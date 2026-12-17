import Foundation
import Testing
@testable import ArgoCore

/// A DM (`D…`) or group DM (`G…`) message from `author`, all fictional.
func dm(_ ts: Double, channel: String = "D1", author: String = "U2", name: String = "Lars Vane",
        group: [(String, String)] = []) -> Item {
    Item(channelId: channel, channelName: nil, ts: String(format: "%.6f", ts), threadTs: nil,
         kind: group.isEmpty ? .dm : .groupDM, authorId: author, authorName: name,
         participants: group.map(\.1), participantIds: group.map(\.0),
         date: Date(timeIntervalSince1970: ts), text: "msg \(ts)", permalink: nil)
}

@Suite struct ConversationTests {
    @Test func groupsDMsPerConversationAndMentionsPerMessage() {
        let pair = [("U3", "Mira Holt"), ("U4", "Owen Pike")]
        let rows = DisplayRow.build([
            dm(30), item(20), dm(10), item(25, kind: .threadMention),
            dm(40, channel: "G9", author: "U3", name: "Mira Holt", group: pair),
            dm(5, channel: "G9", author: "U4", name: "Owen Pike", group: pair),
        ])
        #expect(rows.map(\.id) == ["dm:G9", "dm:D1", item(20).id, item(25, kind: .threadMention).id])
        #expect(rows.map(\.kind) == [.dm, .dm, .channel, .thread])
        let direct = rows[1]
        #expect(direct.count == 2 && direct.last.ts == dm(30).ts && direct.oldest == dm(10).date)
        let group = rows[0]
        #expect(group.isGroup && group.count == 2 && group.last.authorId == "U3")
        #expect(LiveSource.avatarIds(Array(rows.prefix(1))) == ["U3", "U4"])
    }

    @Test func addressedConversationComesBackOnlyWithLaterMessages() throws {
        var state = ArgoState()
        state.merge([dm(10), dm(20), item(15)])
        let marked = state.markAddressed("dm:D1")
        let action = try #require(marked)
        #expect(action.items.count == 2 && action.previousPoint == nil)
        #expect(state.dmAddressedUpTo["D1"] == dm(20).ts)
        #expect(state.rows.map(\.id) == [item(15).id])

        // The poll overlap returns the old messages again: they stay addressed.
        let again = state.merge([dm(10), dm(20)])
        #expect(again.isEmpty)
        // A later message brings the conversation back, counting only itself.
        state.merge([dm(20), dm(30)])
        let back = try #require(state.rows.first { $0.id == "dm:D1" })
        #expect(back.count == 1 && back.last.ts == dm(30).ts)
    }

    @Test func undoRestoresTheConversationAndItsPoint() throws {
        var state = ArgoState()
        state.merge([dm(10)])
        _ = state.markAddressed("dm:D1")
        state.merge([dm(20)])
        let marked = state.markAddressed("dm:D1")
        let second = try #require(marked)
        #expect(second.previousPoint == dm(10).ts)
        state.restore(second)
        #expect(state.dmAddressedUpTo["D1"] == dm(10).ts)
        #expect(state.rows.first?.count == 1)
        // Restored and still addressed up to 10: a re-fetch of 10 does not come back.
        let refetched = state.merge([dm(10)])
        #expect(refetched.isEmpty)
        let nothing = state.markAddressed("dm:nothing")
        #expect(nothing == nil)
    }

    @Test func mentionUndoClearsItsAddressedId() throws {
        var state = ArgoState()
        state.merge([item(10)])
        let marked = state.markAddressed(item(10).id)
        let action = try #require(marked)
        #expect(action.channelId == nil && state.addressed[item(10).id] != nil)
        state.restore(action)
        #expect(state.addressed.isEmpty && state.rows.count == 1)
    }

    @Test func pruneForgetsOldConversationPoints() {
        var state = ArgoState()
        state.merge([dm(10), dm(1_000_000, channel: "D2")])
        _ = state.markAddressed("dm:D1")
        _ = state.markAddressed("dm:D2")
        state.watermark = Date(timeIntervalSince1970: 1_000_000)
        state.pruneAddressed()
        #expect(Array(state.dmAddressedUpTo.keys) == ["D2"])
    }

    @Test func migratesTheFirstStateFormat() throws {
        // The first format: no version, per-message addressed ids for DMs too, items without participantIds.
        let legacy = """
            {
              "addressed": { "C1:100.000000": 100, "D1:200.000000": 200, "D1:150.000000": 150, "G7:90.000000": 90 },
              "openItems": [ { "authorId": "U2", "authorName": "Lars Vane", "channelId": "D1", "date": 250,
                               "kind": "dm", "participants": [], "text": "still open", "ts": "250.000000" } ],
              "selfId": "U1", "selfName": "Ada Quill", "watermark": 260
            }
            """
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("argo-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = Store(url: dir.appendingPathComponent("state.json"))
        try Data(legacy.utf8).write(to: store.url)

        var state = store.load()
        #expect(state.version == 2 && state.selfId == "U1")
        #expect(state.addressed.count == 4)  // mentions stay addressed
        #expect(state.dmAddressedUpTo == ["D1": "200.000000", "G7": "90.000000"])
        #expect(state.rows.map(\.count) == [1])  // the open DM stays open
        #expect(state.openItems[0].participantIds.isEmpty)
        #expect(state.merge([item(100), dm(180)]).isEmpty)
        try store.save(state)
        #expect(store.load() == state)
    }

    @Test func unreadableStateIsMovedAsideNotLost() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("argo-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = Store(url: dir.appendingPathComponent("state.json"))
        try Data("{ not json".utf8).write(to: store.url)
        #expect(store.load(now: Date(timeIntervalSince1970: 42)) == ArgoState())
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("state.unreadable-42.json").path))
    }

    @MainActor @Test func liveSourceMarksAConversationAndUndoes() async throws {
        let fetcher = StubFetcher()
        fetcher.result = [dm(10), dm(20), item(15)]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("argo-test-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let source = LiveSource(fetcher: fetcher, store: Store(url: url), whoami: { ("U1", "Ada Quill") }, login: {},
                                openURL: { _ in })
        try await source.pollOnce()
        #expect(source.rows.map(\.id) == ["dm:D1", item(15).id])
        source.markAddressed("dm:D1")
        #expect(source.rows.map(\.id) == [item(15).id])
        source.undoLastAddressed()
        #expect(source.rows.first?.count == 2)
        #expect(Store(url: url).load().dmAddressedUpTo.isEmpty)
    }
}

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
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("argo-avatars-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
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
        let cache = AvatarCache(directory: dir, lookup: lookup, transport: downloads, now: { clock.now })

        // U00 (system) and B… ids never go to Slack; U9 has no photo; U1 is downloaded.
        let files = await cache.refresh(["U1", "U00", "B12", "U9", "U1"])
        #expect(lookups.batches == [["U1", "U9"]])
        #expect(files.keys.sorted() == ["U1"])
        #expect(try Data(contentsOf: files["U1"]!) == Data([1, 2, 3]))
        #expect(downloads.recorded.count == 1)

        // Within a day: nothing asked, nothing downloaded; a new cache reads the index from disk.
        let again = AvatarCache(directory: dir, lookup: lookup, transport: downloads, now: { clock.now })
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
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("argo-avatars-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let lookups = Recorder()
        let gone = StubTransport { _ in (404, [:], Data()) }
        let cache = AvatarCache(directory: dir, lookup: { ids in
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
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("argo-avatars-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let lookups = Recorder()
        let cache = AvatarCache(directory: dir, lookup: { ids in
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
