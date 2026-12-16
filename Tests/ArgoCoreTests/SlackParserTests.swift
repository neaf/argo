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

    /// Group DMs did not occur in the captured window; this follows the DM block format with
    /// three participants (format partly assumed).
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
    }
}
