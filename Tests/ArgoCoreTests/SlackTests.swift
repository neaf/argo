import Foundation
import Testing
@testable import ArgoCore

@Suite struct SlackParserTests {
    /// Items with bot-flagged DMs hidden unless `bots`, whatever `SlackRules.includeBotFlaggedDMs` says.
    func items(_ name: String, bots: Bool = false) throws -> [Item] {
        try SlackParser.parseSearch(try fixture(name)).hits.compactMap {
            SlackRules.item(from: $0, selfId: fixtureSelfId, includeBotDMs: bots)
        }
    }

    @Test func mentionsFixture() throws {
        let page = try SlackParser.parseSearch(try fixture("mentions"))
        #expect(page.hits.count == 11)
        #expect(page.nextCursor == nil)
        let items = try items("mentions")
        // Two hits are bot-flagged DMs, dropped here (see botFlaggedDMs).
        #expect(items.count == 9)
        #expect(items.filter { $0.kind == .threadMention }.count == 3)
        #expect(items.filter { $0.kind == .channelMention }.count == 6)

        let first = try #require(items.first)
        #expect(first.channelId == "CW7KUKC838J")
        #expect(first.channelName == "#team-orchid")
        #expect(first.authorName == "Dmitri Orlov")
        #expect(first.authorId == "UHVMGNZGEDP")
        #expect(first.ts == "1797243332.356739")
        #expect(first.threadTs == nil)
        #expect(first.date == Date(timeIntervalSince1970: 1797243332.356739))
        #expect(first.permalink?.absoluteString == "https://example-org.slack.com/archives/CW7KUKC838J/p1797243332356739")
        #expect(first.text.hasPrefix("<@UWK1DEGZD8P|Ada Quill> Could you take a look"))
        #expect(first.text.split(separator: "\n").count == 3)
        #expect(first.text.split(separator: "\n").allSatisfy { !$0.hasPrefix(">") })
        #expect(first.participants.isEmpty)
        #expect(first.id == "CW7KUKC838J:1797243332.356739")
    }

    @Test func threadReplyFromPermalink() throws {
        let reply = try #require(try items("mentions").first { $0.ts == "1797259067.324689" })
        #expect(reply.kind == .threadMention)
        #expect(reply.threadTs == "1796813580.942109")
    }

    @Test func threadParentIsChannelMention() throws {
        // Permalink carries thread_ts equal to its own ts, and a "Reply count:" line.
        let parent = try #require(try items("mentions").first { $0.ts == "1797269259.605779" })
        #expect(parent.kind == .channelMention)
        #expect(parent.threadTs == nil)
    }

    @Test func contextLinesAreNotPartOfText() throws {
        let hit = try #require(try SlackParser.parseSearch(try fixture("mentions")).hits.first { $0.ts == "1797260301.715269" })
        #expect(hit.text.split(separator: "\n").count == 2)
        #expect(!hit.text.contains("Message_ts"))
    }

    @Test func dmPagesAndCursor() throws {
        let page1 = try SlackParser.parseSearch(try fixture("dms_page1"))
        #expect(page1.hits.count == 8)
        #expect(page1.nextCursor == "Q1VSUkVOVF9QQUdFOjI=")
        let dms = try items("dms_page1")
        #expect(dms.count == 8)
        #expect(dms.allSatisfy { $0.kind == .dm && $0.channelName == nil && $0.participants.isEmpty })

        let page2 = try SlackParser.parseSearch(try fixture("dms_page2"))
        #expect(page2.hits.count == 7)
        #expect(page2.nextCursor == nil)
        // The last hit is flagged [BOT] even with include_bots:false.
        #expect(page2.hits.last?.isBot == true)
        #expect(try items("dms_page2").count == 6)
    }

    @Test func botFlaggedDMs() throws {
        let shown = try items("mentions", bots: true)
        #expect(shown.count == 11)
        #expect(shown.filter { $0.kind == .dm }.map(\.channelId) == ["DGP7U9U555H", "DNVF6BU5E84"])
        #expect(try items("dms_page2", bots: true).count == 7)

        // The default follows the one switch in SlackRules.
        let bot = try #require(try SlackParser.parseSearch(try fixture("dms_page2")).hits.last)
        #expect((SlackRules.item(from: bot, selfId: fixtureSelfId) != nil) == SlackRules.includeBotFlaggedDMs)
    }

    @Test func ownMessagesAreExcluded() throws {
        let page = try SlackParser.parseSearch(try fixture("dms_page1"))
        var mine = try #require(page.hits.first)
        mine.authorId = fixtureSelfId
        #expect(SlackRules.item(from: mine, selfId: fixtureSelfId) == nil)
    }

    @Test func profileFixture() throws {
        let me = try SlackParser.parseProfile(try fixture("profile"))
        #expect(me.id == fixtureSelfId)
        #expect(me.name == "Ada Quill")
    }

    /// No group DM was captured; this follows the DM block format with three participants
    /// (format partly assumed).
    @Test func groupDM() throws {
        let results = """
            # Search Results for: \n\n## Messages (1 results)
            ### Result 1 of 1
            Channel: DM (ID: C0GROUP1234)
            Participants: Ada Quill (ID: UWK1DEGZD8P), Lars Vane (ID: UJ1YDJAES3L), Cora Holm (ID: UC1BVVQF9K0)
            From: Lars Vane <lars.vane@example.com> (ID: UJ1YDJAES3L) \nTime: 2026-12-15 10:00:00 CET
            Message_ts: 1797325200.000100
            Permalink: [link](https://example-org.slack.com/archives/C0GROUP1234/p1797325200000100)
            Text: \n> Lunch at noon?

            ---

            """
        let page = try SlackParser.parseSearch(executeText(results: results))
        let item = try #require(page.hits.first.flatMap { SlackRules.item(from: $0, selfId: fixtureSelfId) })
        #expect(item.kind == .groupDM)
        #expect(item.participants == ["Lars Vane", "Cora Holm"])
        #expect(item.text == "Lunch at noon?")
    }

    @Test func mpdmChannelNameCountsAsGroupDM() throws {
        let results = """
            ### Result 1 of 1
            Channel: #mpdm-ada.quill--lars.vane--cora.holm-1 (ID: C0GROUP1234)
            From: Lars Vane (ID: UJ1YDJAES3L) \nMessage_ts: 1797325200.000100
            Text: \n> hi
            """
        let hit = try #require(SlackParser.parseResults(results).first)
        #expect(hit.isDM)
        #expect(SlackRules.item(from: hit, selfId: fixtureSelfId)?.kind == .groupDM)
    }

    @Test func truncatedResultIsAnError() throws {
        let cut = String(try fixture("mentions").prefix(2000))
            + "\n\n--- TRUNCATED ---\nResponse was ~8,337 tokens. Use more specific code to filter results."
        #expect(throws: SlackFormatError.truncated) { try SlackParser.parseSearch(cut) }
    }

    @Test func plainTextSlackErrorIsReported() throws {
        let text = String(decoding: json([["type": "text", "text": "Error: channel_not_found"]]), as: UTF8.self)
        #expect(throws: SlackFormatError.slackError("Error: channel_not_found")) { try SlackParser.parseSearch(text) }
    }

    @Test func cursorSentenceVariants() {
        #expect(SlackParser.cursor(in: "For the next page of results use cursor `Q1VSUkVOVF9QQUdFOjI=`\n") == "Q1VSUkVOVF9QQUdFOjI=")
        #expect(SlackParser.cursor(in: "Use cursor: \"abc123XYZ\" for more") == "abc123XYZ")
        #expect(SlackParser.cursor(in: "End of results - No more pages available.\n") == nil)
        #expect(SlackParser.cursor(in: "Next cursor: dGVzdDoy9") == "dGVzdDoy9")
        // A sentence about the cursor, not a cursor: no endless paging on a plain word.
        #expect(SlackParser.cursor(in: "To page, use the cursor parameter with the value shown.") == nil)
    }
}

// MARK: Code-mode scripts

@Suite struct CodeModeTests {
    @Test func buildsSearchScript() throws {
        let args = SlackRules.searchArguments(.mentions, selfId: "U1", after: 100, limit: 20, cursor: nil)
        let js = try CodeMode.script(tool: "slack_search_public_and_private", arguments: args)
        #expect(js.hasPrefix("async () => { return await codemode.slack_mcp_slack_search_public_and_private({"))
        #expect(js.contains(#""keywords":["<@U1>"]"#))
        #expect(!js.contains("filters"))
    }

    @Test func allowsReadAndSearchTools() throws {
        try CodeMode.validate("async () => codemode.slack_mcp_slack_read_thread({})")
        try CodeMode.validate("async () => codemode.slack_mcp_slack_read_user_profile({})")
        try CodeMode.validate(#"async () => codemode.slack_mcp_slack_search_users({q: "send it"})"#)
    }

    @Test(arguments: [
        "async () => codemode.slack_mcp_slack_send_message({channel_id: 'C1', message: 'hi'})",
        "async () => codemode.slack_mcp_slack_schedule_message({})",
        "async () => codemode.slack_mcp_slack_send_message_draft({})",
        "async () => codemode['slack_mcp_slack_send_message']({})",
        "async () => { const c = codemode; return c.x({}) }",
        "async () => codemode.linear_create_issue({})",
        "async () => { await codemode.slack_mcp_slack_read_thread({}); return postIt() }",
        "async () => codemode.slack_mcp_slack_read_thread({x: `${codemode.slack_mcp_slack_send_message({})}`})",
        "async () => eval('codemode.slack_mcp_slack_send_message({})')",
    ])
    func refusesAnythingElse(_ js: String) {
        #expect(throws: SlackError.self) { try CodeMode.validate(js) }
    }

    @Test func refusesBuildingWriteToolScript() {
        #expect(throws: SlackError.self) { try CodeMode.script(tool: "slack_send_message", arguments: [:]) }
    }

    @Test func searchArgumentsFollowGatewayNotes() {
        let mentions = SlackRules.searchArguments(.mentions, selfId: "U9", after: 5, limit: 20, cursor: "abc")
        #expect(mentions["keywords"] == [.string("<@U9>")])
        #expect(mentions["filters"] == nil)
        #expect(mentions["natural_language_query"] == "")
        #expect(mentions["response_format"] == "detailed")
        #expect(mentions["sort"] == "timestamp")
        #expect(mentions["cursor"] == "abc")

        let dms = SlackRules.searchArguments(.dms, selfId: "U9", after: 5, limit: 8, cursor: nil)
        #expect(dms["channel_types"] == "im,mpim")
        #expect(dms["filters"] == "-from:<@U9>")
        #expect(dms["include_bots"] == false)
        #expect(dms["keywords"] == nil)
        #expect(dms["limit"] == 8)
        #expect(dms["after"] == 5)
    }
}

// MARK: Reader

let serverListDisabled = "- Slack MCP (slack-mcp): ✗ disabled\n"

/// The `limit` of each search script sent, in order.
func searchLimits(_ tools: StubTools) -> [Int] {
    tools.scripts.compactMap { js in js.firstMatch(of: #/"limit":(\d+)/#).flatMap { Int($0.1) } }
}

@Suite struct SlackReaderTests {
    @Test func paginatesWithCursor() async throws {
        let page1 = try fixture("dms_page1"), page2 = try fixture("dms_page2")
        let tools = StubTools { name, args in
            if name == "portal_list_servers" { return serverListEnabled }
            guard case .string(let js)? = args["code"] else { return "" }
            return js.contains("Q1VSUkVOVF9QQUdFOjI=") ? page2 : page1
        }
        let reader = SlackReader(tools: tools)
        let result = try await reader.read(.dms, selfId: fixtureSelfId, after: 100)
        #expect(result.pages == 2)
        #expect(result.hits == 15)
        #expect(result.complete)
        #expect(result.newest == result.items.map(\.date).max())
        #expect(result.items.count == (SlackRules.includeBotFlaggedDMs ? 15 : 14))
        #expect(tools.toolNames == ["portal_list_servers", "portal_codemode_execute", "portal_codemode_execute"])
        #expect(tools.scripts.allSatisfy { (try? CodeMode.validate($0)) != nil })
    }

    @Test func stopsAtTenPagesAndSaysSo() async throws {
        let page1 = try fixture("dms_page1")  // always offers a next page
        let tools = StubTools { name, _ in name == "portal_list_servers" ? serverListEnabled : page1 }
        let result = try await SlackReader(tools: tools).read(.dms, selfId: fixtureSelfId, after: 100)
        #expect(result.pages == SlackReader.maxPages)
        #expect(!result.complete)
        #expect(result.newest != nil)
    }

    @Test func halvesPageSizeWhenTruncated() async throws {
        let full = try fixture("mentions")
        let tools = StubTools { name, args in
            if name == "portal_list_servers" { return serverListEnabled }
            guard case .string(let js)? = args["code"] else { return "" }
            return js.contains(#""limit":20"#) ? "[...]\n\n--- TRUNCATED ---\nResponse was ~9,000 tokens." : full
        }
        let result = try await SlackReader(tools: tools).read(.mentions, selfId: fixtureSelfId, after: 1)
        #expect(result.items.count == (SlackRules.includeBotFlaggedDMs ? 11 : 9))
        #expect(searchLimits(tools) == [20, 10])
    }

    /// A cut page halves the size for the rest of that read only; the next read starts at 20 again.
    @Test func smallerPageSizeLastsOneRead() async throws {
        let page1 = try fixture("dms_page1"), page2 = try fixture("dms_page2")
        let tools = StubTools { name, args in
            if name == "portal_list_servers" { return serverListEnabled }
            guard case .string(let js)? = args["code"] else { return "" }
            if js.contains(#""limit":20"#) && !js.contains("Q1VSUkVOVF9QQUdFOjI=") { return "x\n--- TRUNCATED ---" }
            return js.contains("Q1VSUkVOVF9QQUdFOjI=") ? page2 : page1
        }
        let reader = SlackReader(tools: tools)
        let first = try await reader.read(.dms, selfId: fixtureSelfId, after: 100)
        #expect(first.pages == 2 && first.complete)
        #expect(searchLimits(tools) == [20, 10, 10])
        _ = try await reader.read(.dms, selfId: fixtureSelfId, after: 100)
        #expect(searchLimits(tools) == [20, 10, 10, 20, 10, 10])
        _ = try await reader.read(.mentions, selfId: fixtureSelfId, after: 100)
        #expect(searchLimits(tools).dropFirst(6) == [20, 10, 10])  // another query starts at 20 too
    }

    @Test func truncatedAtTheSmallestSizeIsAnError() async throws {
        let tools = StubTools { name, _ in name == "portal_list_servers" ? serverListEnabled : "x\n--- TRUNCATED ---" }
        await #expect(throws: SlackFormatError.truncated) {
            _ = try await SlackReader(tools: tools).read(.mentions, selfId: fixtureSelfId, after: 1)
        }
        #expect(searchLimits(tools) == [20, 10, 5, 2])
    }

    /// Off, toggled without a link, then read again and on: the reads go ahead.
    @Test func enablesSlackServerWhenOff() async throws {
        let toggles = Counter()
        let tools = StubTools { name, _ in
            switch name {
            case "portal_list_servers": return toggles.value > 0 ? serverListEnabled : serverListDisabled
            case "portal_toggle_single_server": toggles.bump(); return "Server slack-mcp enabled."
            default: return try fixture("profile")
            }
        }
        let me = try await SlackReader(tools: tools).whoami()
        #expect(me.id == fixtureSelfId)
        #expect(tools.toolNames == ["portal_list_servers", "portal_toggle_single_server", "portal_list_servers",
                                    "portal_codemode_execute"])
        let toggle = try #require(tools.calls.first { $0.0 == "portal_toggle_single_server" })
        #expect(toggle.1 == ["server_id": "slack-mcp", "action": "toggle"])
    }

    /// A toggle without a link and a list that still says off: no Slack, and no Slack call sent.
    @Test func toggleWithoutLinkThatLeavesSlackOffReportsNoSlack() async throws {
        let tools = StubTools { name, _ in
            name == "portal_list_servers" ? serverListDisabled : "Server slack-mcp toggled."
        }
        await #expect(throws: SlackError.noSlackServer) { _ = try await SlackReader(tools: tools).whoami() }
        #expect(tools.toolNames == ["portal_list_servers", "portal_toggle_single_server", "portal_list_servers"])
    }

    @Test func noSlackServerListed() async throws {
        let tools = StubTools { _, _ in "- Linear MCP (linear-mcp-server): ✓ enabled" }
        await #expect(throws: SlackError.noSlackServer) { _ = try await SlackReader(tools: tools).whoami() }
        #expect(tools.toolNames == ["portal_list_servers"])
    }

    @Test func toggleAskingForSlackConsentSurfacesTheLink() async throws {
        let tools = StubTools { name, _ in
            name == "portal_list_servers" ? serverListDisabled
                : "Authorization required: https://gw.example/oauth/slack?state=1"
        }
        await #expect(throws: SlackError.slackAuthorization(URL(string: "https://gw.example/oauth/slack?state=1")!)) {
            _ = try await SlackReader(tools: tools).whoami()
        }
    }

    @Test func serverListOnlyCheckedOnce() async throws {
        let tools = StubTools { name, _ in name == "portal_list_servers" ? serverListEnabled : try fixture("profile") }
        let reader = SlackReader(tools: tools)
        _ = try await reader.whoami()
        _ = try await reader.whoami()
        #expect(tools.toolNames.filter { $0 == "portal_list_servers" }.count == 1)
    }

    /// Calls that arrive while the check runs wait for it instead of starting their own.
    @Test func concurrentCallsShareOneServerCheck() async throws {
        let tools = StubTools { name, _ in name == "portal_list_servers" ? serverListEnabled : try fixture("profile") }
        let reader = SlackReader(tools: tools)
        async let a = reader.whoami()
        async let b = reader.whoami()
        async let c = reader.read(.mentions, selfId: fixtureSelfId, after: 1)
        _ = try await (a, b)
        _ = try? await c
        #expect(tools.toolNames.filter { $0 == "portal_list_servers" }.count == 1)
    }

    @Test func failedServerCheckRunsAgain() async throws {
        let lists = Counter()
        let tools = StubTools { name, _ in
            guard name == "portal_list_servers" else { return try fixture("profile") }
            lists.bump()
            if lists.value == 1 { throw GatewayError.http(502, "bad gateway") }
            return serverListEnabled
        }
        let reader = SlackReader(tools: tools)
        await #expect(throws: GatewayError.self) { _ = try await reader.whoami() }
        _ = try await reader.whoami()
        _ = try await reader.whoami()
        #expect(lists.value == 2)
    }
}

// MARK: Slack access after sign-in

@Suite struct SlackAccessTests {
    let portal = [PortalTools.listServers, PortalTools.execute]

    @Test func toggleWithoutLinkIsConfirmedByAnotherRead() async throws {
        let toggles = Counter()
        let tools = StubTools { name, _ in
            if name == PortalTools.toggleServer { toggles.bump(); return "done" }
            return toggles.value > 0 ? serverListEnabled : serverListDisabled
        }
        #expect(try await SlackAccess.confirm(toolNames: portal, tools: tools) == .ready)
        #expect(tools.toolNames == [PortalTools.listServers, PortalTools.toggleServer, PortalTools.listServers])
    }

    @Test func toggleWithoutLinkThatLeavesSlackOffIsNoSlack() async throws {
        let tools = StubTools { name, _ in name == PortalTools.toggleServer ? "done" : serverListDisabled }
        #expect(try await SlackAccess.confirm(toolNames: portal, tools: tools) == .noSlack)
        #expect(tools.toolNames == [PortalTools.listServers, PortalTools.toggleServer, PortalTools.listServers])
    }

    @Test func noPortalToolsIsNoSlack() async throws {
        let tools = StubTools { _, _ in serverListEnabled }
        #expect(try await SlackAccess.confirm(toolNames: [PortalTools.execute], tools: tools) == .noSlack)
        #expect(tools.toolNames.isEmpty)
    }

    /// While the approval page is open: list and profile only, never a toggle, and no second list
    /// read from the reader's own check.
    @Test func answersReadsButNeverToggles() async throws {
        let off = StubTools { name, _ in name == PortalTools.listServers ? serverListDisabled : "done" }
        #expect(await SlackAccess.answers(SlackReader(tools: off)) == false)
        #expect(off.toolNames == [PortalTools.listServers])

        let on = StubTools { name, _ in name == PortalTools.listServers ? serverListEnabled : try fixture("profile") }
        #expect(await SlackAccess.answers(SlackReader(tools: on)) == true)
        #expect(on.toolNames == [PortalTools.listServers, PortalTools.execute])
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

let gravatarPic = "https://secure.gravatar.com/avatar/abc.jpg?s=512&d=https%3A%2F%2Fa.slack-edge.com%2Fx.png"

@Suite struct AvatarTests {
    @Test func batchScriptPassesTheWhitelist() throws {
        let js = try CodeMode.batchScript(tool: AvatarLookup.tool, argumentsList: ["U1", "U2"].map(AvatarLookup.arguments))
        #expect(js.contains("Promise.allSettled([codemode.slack_mcp_slack_search_users({"))
        #expect(js.contains(#""keywords":["<@U2>"]"#))
        #expect(throws: SlackError.self) {
            try CodeMode.batchScript(tool: AvatarLookup.tool, argumentsList: Array(repeating: [:], count: 5))
        }
        #expect(throws: SlackError.self) {
            try CodeMode.batchScript(tool: "slack_send_message", argumentsList: [[:]])
        }
    }

    @Test func parsesPhotosAndSizesThem() throws {
        let text = searchUsersResult([
            userContent("U1", pic: "https://avatars.slack-edge.com/2026-01-02/123_abc_original.jpg"),
            nil,
            userContent("U3", pic: gravatarPic),
            userContent("U4", pic: "https://avatars.slack-edge.com/2026-01-02/456_def_512.png"),
        ])
        let found = try AvatarLookup.parse(text, ids: ["U1", "U2", "U3", "U4", "U5"])
        #expect(found["U1"] == .photo(URL(string: "https://avatars.slack-edge.com/2026-01-02/123_abc_72.jpg")!))
        #expect(found["U2"] == .failed)   // the call rejected
        #expect(found["U3"] == AvatarLookup.Result.none)  // Gravatar default: no Slack photo
        #expect(found["U4"] == .photo(URL(string: "https://avatars.slack-edge.com/2026-01-02/456_def_72.png")!))
        #expect(found["U5"] == .failed)   // no answer for it
        #expect(throws: SlackFormatError.self) { try AvatarLookup.parse("--- TRUNCATED ---", ids: ["U1"]) }
    }

    @Test func readerLooksUpThroughExecute() async throws {
        let tools = StubTools { name, _ in
            if name == "portal_list_servers" { return serverListEnabled }
            return searchUsersResult([userContent("U1", pic: "https://avatars.slack-edge.com/a/1_x_original.png")])
        }
        let found = try await SlackReader(tools: tools).avatars(["U1"])
        #expect(found["U1"] == .photo(URL(string: "https://avatars.slack-edge.com/a/1_x_72.png")!))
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
            var out: [String: AvatarLookup.Result] = [:]
            for id in ids { out[id] = id == "U1" ? .photo(photo) : AvatarLookup.Result.none }
            return out
        }
        let cache = AvatarCache(directory: dir.url, lookup: lookup, transport: downloads, now: { clock.now })

        // U00 (system) and B… ids never go to Slack; U9 has no photo; U1 is downloaded.
        let files = await cache.refresh(["U1", "U00", "B12", "U9", "U1"])
        #expect(lookups.batches == [["U1", "U9"]])
        #expect(files.keys.sorted() == ["U1"])
        #expect(try Data(contentsOf: files["U1"]!) == Data([1, 2, 3]))
        #expect(downloads.recorded.count == 1)
        #expect(downloads.recorded.first?.timeoutInterval == RequestTimeout.avatarDownload)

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
            return Dictionary(uniqueKeysWithValues: ids.map {
                ($0, AvatarLookup.Result.photo(URL(string: "https://avatars.slack-edge.com/a/\($0)_72.jpg")!))
            })
        }, transport: gone)
        let ids = (1...6).map { "U\($0)00X" }
        #expect(await cache.refresh(ids).isEmpty)
        #expect(lookups.batches.map(\.count) == [4, 2])
        _ = await cache.refresh(ids)
        #expect(lookups.batches.count == 2)  // "none" is cached for the day
    }

    /// 403 and 410 mean "gone" like 404: no photo for the day, no new download.
    @Test(arguments: [403, 410]) func goneDownloadCachesNone(status: Int) async throws {
        let dir = TempDir("argo-avatars")
        defer { dir.remove() }
        let lookups = Recorder()
        let gone = StubTransport { _ in (status, [:], Data()) }
        let cache = AvatarCache(directory: dir.url, lookup: { ids in
            lookups.add(ids)
            return ["U1": .photo(URL(string: "https://avatars.slack-edge.com/a/1_x_72.jpg")!)]
        }, transport: gone)
        #expect(await cache.refresh(["U1"]).isEmpty)
        #expect(await cache.refresh(["U1"]).isEmpty)
        #expect(lookups.batches.count == 1 && gone.recorded.count == 1)
    }

    /// A first run with many senders: at most 5 executes of 4 per refresh, the rest next time.
    @Test func refreshStopsAtFiveBatches() async throws {
        let dir = TempDir("argo-avatars")
        defer { dir.remove() }
        let lookups = Recorder()
        let cache = AvatarCache(directory: dir.url, lookup: { ids in
            lookups.add(ids)
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, AvatarLookup.Result.none) })
        }, transport: StubTransport { _ in (500, [:], Data()) })
        let ids = (1...25).map { "U\($0)X" }
        _ = await cache.refresh(ids)
        #expect(lookups.batches.count == AvatarCache.maxBatchesPerRefresh)
        #expect(lookups.batches.flatMap { $0 } == Array(ids.prefix(20)))
        _ = await cache.refresh(ids)
        #expect(Array(lookups.batches.dropFirst(AvatarCache.maxBatchesPerRefresh)) == [Array(ids[20..<24]), [ids[24]]])
    }

    /// An id becomes a file name: one from a hand-edited state file that is not a plain user id
    /// is never looked up.
    @Test func onlyPlainUserIdsAreLookedUp() {
        for id in ["U1", "UWK1DEGZD8P"] { #expect(AvatarCache.isLookupable(id), "\(id)") }
        for id in ["U00", "U", "B12", "U/../x", "U1.jpg", "u1", "U1 ", ""] { #expect(!AvatarCache.isLookupable(id), "\(id)") }
    }

    /// Two people in one answer: each gets only the photo of their own block.
    @Test func photoComesFromTheAskedUsersBlock() {
        let text = """
            ### Result 1 of 2\\nName: Mira Holt\\nUser ID: U12\\nProfile Pic: [Photo](https://avatars.slack-edge.com/a/12_x_original.jpg)\\n
            ### Result 2 of 2\\nName: Ivo Lund\\nUser ID: U1\\nTitle: Engineer\\n
            """
        #expect(AvatarLookup.photoURL(in: text, userId: "U12")?.absoluteString == "https://avatars.slack-edge.com/a/12_x_original.jpg")
        #expect(AvatarLookup.photoURL(in: text, userId: "U1") == nil)  // no photo in U1's own block
        #expect(AvatarLookup.photoURL(in: text, userId: "U9") == nil)  // not in the answer
        let lone = "Profile Pic: [Photo](https://avatars.slack-edge.com/a/9_x_original.jpg)"
        #expect(AvatarLookup.photoURL(in: lone, userId: "U9") != nil)
    }

    @Test func noIdsAskNothing() async throws {
        let tools = StubTools { _, _ in Issue.record("called"); return "" }
        #expect(try await SlackReader(tools: tools).avatars([]).isEmpty)
    }

    @Test func failedBatchIsRetriedNextTime() async throws {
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

    /// One lookup in a batch rejects (a rate limit, say): it is asked again at the next refresh,
    /// not cached as "no photo" for a day, while the others in its batch are cached.
    @Test func rejectedLookupIsRetriedAtTheNextRefresh() async throws {
        let dir = TempDir("argo-avatars")
        defer { dir.remove() }
        let lookups = Recorder()
        let photo = "https://avatars.slack-edge.com/a/1_x_original.jpg"
        let tools = StubTools { name, _ in
            if name == "portal_list_servers" { return serverListEnabled }
            // First execute: U1 rejects, U2 answers; later ones: U1 answers.
            return lookups.batches.count == 1 ? searchUsersResult([nil, userContent("U2", pic: gravatarPic)])
                : searchUsersResult([userContent("U1", pic: photo)])
        }
        let reader = SlackReader(tools: tools)
        let cache = AvatarCache(directory: dir.url, lookup: { ids in
            lookups.add(ids)
            return try await reader.avatars(ids)
        }, transport: StubTransport { _ in (200, [:], Data([7])) })

        #expect(await cache.refresh(["U1", "U2"]).isEmpty)
        #expect(await cache.refresh(["U1", "U2"]).keys.sorted() == ["U1"])
        #expect(lookups.batches == [["U1", "U2"], ["U1"]])  // U2's Gravatar is cached as none
    }

    /// A Gravatar default through the whole path: no download, cached as none for the day.
    @Test func gravatarURLCachesNone() async throws {
        let dir = TempDir("argo-avatars")
        defer { dir.remove() }
        let tools = StubTools { name, _ in
            name == "portal_list_servers" ? serverListEnabled : searchUsersResult([userContent("U3", pic: gravatarPic)])
        }
        let reader = SlackReader(tools: tools)
        let downloads = StubTransport { _ in (200, [:], Data([1])) }
        let cache = AvatarCache(directory: dir.url, lookup: { try await reader.avatars($0) }, transport: downloads)
        #expect(await cache.refresh(["U3"]).isEmpty)
        #expect(await cache.refresh(["U3"]).isEmpty)
        #expect(tools.toolNames.filter { $0 == PortalTools.execute }.count == 1)
        #expect(downloads.recorded.isEmpty)
        let index = try String(contentsOf: dir.file("index.json"), encoding: .utf8)
        #expect(index.contains("\"U3\"") && !index.contains("\"url\""))
    }
}
