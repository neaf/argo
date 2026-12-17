import Foundation
import Testing
@testable import ArgoCore

@Suite struct ListStateTests {
    @Test func mergeDedupesAndSortsOldestFirst() {
        var state = ListState()
        let added = state.merge([item(30), item(10), item(30)])
        #expect(added.count == 2)
        #expect(state.openItems.map(\.date.timeIntervalSince1970) == [10, 30])
        #expect(state.merge([item(10), item(20)]).count == 1)
        #expect(state.openItems.count == 3)
    }

    @Test func openMessagesKeepTheirCapturedText() {
        var state = ListState()
        state.merge([item(10)])
        let edited = Item(channelId: "C1", channelName: "#c", ts: item(10).ts, threadTs: nil, kind: .channelMention,
                          authorId: "U2", authorName: "Lars Vane", participants: [],
                          date: Date(timeIntervalSince1970: 10), text: "edited later", permalink: nil)
        #expect(state.merge([edited]).isEmpty)
        #expect(state.openItems.map(\.text) == ["hi"])
    }

    @Test func addressedItemsAreNotResurrected() {
        var state = ListState()
        state.merge([item(10), item(20)])
        let gone = state.markAddressed(item(10).id)
        #expect(gone?.items.map(\.ts) == [item(10).ts])
        state.merge([item(10), item(20)])
        #expect(state.openItems.map(\.id) == [item(20).id])
        state.restore(gone!)
        #expect(state.openItems.map(\.id) == [item(10).id, item(20).id])
        #expect(state.addressed.isEmpty)
    }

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
        #expect(ConnectionSession.avatarIds(Array(rows.prefix(1))) == ["U3", "U4"])
    }

    @Test func addressedConversationComesBackOnlyWithLaterMessages() throws {
        var state = ListState()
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
        var state = ListState()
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
        var state = ListState()
        state.merge([item(10)])
        let marked = state.markAddressed(item(10).id)
        let action = try #require(marked)
        #expect(action.channelId == nil && state.addressed[item(10).id] != nil)
        state.restore(action)
        #expect(state.addressed.isEmpty && state.rows.count == 1)
    }

    @Test func pruneKeepsRecentAddressedIdsAndPoints() {
        var state = ListState()
        state.merge([item(10), item(1_000_000), dm(10), dm(1_000_000, channel: "D2")])
        _ = state.markAddressed(item(10).id)
        _ = state.markAddressed(item(1_000_000).id)
        _ = state.markAddressed("dm:D1")
        _ = state.markAddressed("dm:D2")
        state.watermarks = [.mentions: Date(timeIntervalSince1970: 1_000_000), .dms: Date(timeIntervalSince1970: 1_000_000)]
        state.prune()
        #expect(Array(state.addressed.keys) == [item(1_000_000).id])
        #expect(Array(state.dmAddressedUpTo.keys) == ["D2"])
    }

    @Test func pruneCountsTheOldestWatermark() {
        var state = ListState()
        state.merge([item(10)])
        _ = state.markAddressed(item(10).id)
        // The mentions query is held back near its old hits: they may come back, so stay addressed.
        state.watermarks = [.mentions: Date(timeIntervalSince1970: 100), .dms: Date(timeIntervalSince1970: 10_000_000)]
        state.prune()
        #expect(state.addressed.count == 1)
    }
}

@Suite struct PollPlanTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    func read(complete: Bool, newest: Double?) -> QueryRead {
        QueryRead(items: [], complete: complete, newest: newest.map(Date.init(timeIntervalSince1970:)),
                  hits: complete ? 3 : 200, pages: complete ? 1 : 10)
    }

    @Test func firstRunLooksBack24HoursAndTheOverlap() {
        #expect(PollPlan.after(.mentions, watermarks: [:], now: now) == 1_000_000 - 86_400 - 120)
        #expect(PollPlan.after(.dms, watermarks: [:], now: now) == 1_000_000 - 86_400 - 120)
    }

    @Test func quietWeekAsksOnlyFromTheLastPoll() {
        // A week without messages: each complete read moved the watermark to its poll's start.
        var marks: [SlackQuery: Date] = [:]
        var poll = now
        for _ in 0..<7 * 24 * 60 {
            marks[.dms] = PollPlan.advance(marks[.dms], read: read(complete: true, newest: nil), pollStart: poll)
            poll = poll.addingTimeInterval(60)
        }
        let lastPoll = poll.addingTimeInterval(-60)
        #expect(PollPlan.after(.dms, watermarks: marks, now: poll) == Int(lastPoll.timeIntervalSince1970) - 120)
    }

    @Test func completeReadAdvancesToThePollStart() {
        let old = Date(timeIntervalSince1970: 500)
        #expect(PollPlan.advance(old, read: read(complete: true, newest: 900), pollStart: now) == now)
        #expect(PollPlan.advance(nil, read: read(complete: true, newest: nil), pollStart: now) == now)
    }

    @Test func cappedReadAdvancesOnlyToItsNewestHit() {
        let old = Date(timeIntervalSince1970: 500)
        #expect(PollPlan.advance(old, read: read(complete: false, newest: 700), pollStart: now) == Date(timeIntervalSince1970: 700))
        // Never back: hits older than the watermark leave it where it was.
        #expect(PollPlan.advance(old, read: read(complete: false, newest: 400), pollStart: now) == old)
        #expect(PollPlan.advance(now, read: read(complete: true, newest: nil), pollStart: old) == now)
        // First run stopped at the cap: from its newest hit.
        #expect(PollPlan.advance(nil, read: read(complete: false, newest: 990_000), pollStart: now)
            == Date(timeIntervalSince1970: 990_000))
    }

    @Test func backoffGrowsAndCaps() {
        #expect(PollPlan.delay(afterFailures: 0) == 60)
        #expect(PollPlan.delay(afterFailures: 1) == 120)
        #expect(PollPlan.delay(afterFailures: 2) == 240)
        #expect(PollPlan.delay(afterFailures: 3) == 480)
        #expect(PollPlan.delay(afterFailures: 4) == 900)
        #expect(PollPlan.delay(afterFailures: 20) == 900)
    }
}
