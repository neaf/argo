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
        #expect(LiveSource.avatarIds(Array(rows.prefix(1))) == ["U3", "U4"])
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

@MainActor @Suite struct LiveSourceTests {
    func makeSource(_ fetcher: StubFetcher, _ dir: TempDir, user: String = "U1",
                    now: @escaping @Sendable () -> Date = Date.init) -> LiveSource {
        LiveSource(endpoint: testEndpoint, fetcher: fetcher, stateFile: StateFile(url: dir.file("state.json"), now: now),
                   whoami: { (user, "Ada Quill") }, login: {}, openURL: { _ in }, now: now)
    }

    func saved(_ dir: TempDir, userId: String? = nil) async -> StateLoad {
        await StateFile(url: dir.file("state.json")).load(owner: ConnectionOwner(endpoint: testEndpoint, userId: userId))
    }

    @Test func pollMarkUndoAndPersist() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.result = [item(20), item(10)]
        let source = makeSource(fetcher, dir)
        var changes = 0
        source.onChange = { changes += 1 }

        try await source.pollOnce()
        #expect(source.rows.map(\.last.ts) == [item(10).ts, item(20).ts])
        if case .ok = source.status {} else { Issue.record("status should be ok, got \(source.status)") }

        source.markAddressed(item(10).id)
        #expect(source.rows.map(\.last.ts) == [item(20).ts])
        try await source.pollOnce()
        #expect(source.rows.count == 1)

        source.undoLastAddressed()
        #expect(source.rows.count == 2)
        source.undoLastAddressed()   // only one level of undo
        #expect(source.rows.count == 2)
        #expect(changes >= 4)

        await source.flushSaves()
        guard case .loaded(let reloaded) = await saved(dir, userId: "U1") else { Issue.record("not saved"); return }
        #expect(reloaded.openItems.count == 2)
        #expect(reloaded.owner == ConnectionOwner(endpoint: testEndpoint, userId: "U1"))
        #expect(Set(reloaded.watermarks.keys) == [.mentions, .dms])
    }

    @Test func cappedMentionsKeepTheirWatermarkWhileDMsMoveOn() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let clock = Clock(Date(timeIntervalSince1970: 1_000_000))
        let fetcher = StubFetcher()
        // The mentions query stops at the page cap at hit 950_500; the DM query reads newer items.
        fetcher.reads[.mentions] = QueryRead(items: [item(950_000), item(950_500)], complete: false,
                                             newest: Date(timeIntervalSince1970: 950_500), hits: 200, pages: 10)
        fetcher.reads[.dms] = QueryRead(items: [dm(999_000)], complete: true,
                                        newest: Date(timeIntervalSince1970: 999_000), hits: 1, pages: 1)
        let source = makeSource(fetcher, dir, now: { clock.now })
        try await source.pollOnce()
        #expect(source.rows.count == 3)

        clock.now = clock.now.addingTimeInterval(60)
        fetcher.reads = [:]
        try await source.pollOnce()
        // Mentions continue from their newest read hit; DMs from the first poll's start.
        #expect(fetcher.afters(.mentions) == [1_000_000 - 86_400 - 120, 950_500 - 120])
        #expect(fetcher.afters(.dms) == [1_000_000 - 86_400 - 120, 1_000_000 - 120])

        await source.flushSaves()
        guard case .loaded(let state) = await saved(dir) else { Issue.record("not saved"); return }
        #expect(state.watermarks == [.mentions: Date(timeIntervalSince1970: 1_000_060),
                                     .dms: Date(timeIntervalSince1970: 1_000_060)])
    }

    @Test func savedRowsShowBeforeTheFirstPoll() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        var old = ListState(owner: ConnectionOwner(endpoint: testEndpoint, userId: "U1"))
        old.merge([item(10)])
        try await StateFile(url: dir.file("state.json")).save(old)

        let fetcher = StubFetcher()
        fetcher.error = GatewayError.signedOut
        let source = makeSource(fetcher, dir)
        await source.loadSaved()
        #expect(source.rows.map(\.id) == [item(10).id])
    }

    @Test func anotherSlackUserStartsAFreshListAndSetsTheOldAside() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        var old = ListState(owner: ConnectionOwner(endpoint: testEndpoint, userId: "U9"))
        old.merge([item(10)])
        try await StateFile(url: dir.file("state.json")).save(old)

        let fetcher = StubFetcher()
        fetcher.result = [item(20)]
        let clock = Clock(Date(timeIntervalSince1970: 5000))
        let source = makeSource(fetcher, dir, user: "U1", now: { clock.now })
        try await source.pollOnce()
        #expect(source.rows.map(\.id) == [item(20).id])
        #expect(source.status == .error(LiveSource.setAside))
        #expect(FileManager.default.fileExists(atPath: dir.file("state.set-aside-5000.json").path))

        // The note goes after a while; the list stays the new user's.
        clock.now = clock.now.addingTimeInterval(LiveSource.noticeDuration + 1)
        try await source.pollOnce()
        #expect(source.status == .ok(lastCheck: clock.now))
        await source.flushSaves()
        guard case .loaded(let state) = await saved(dir) else { Issue.record("not saved"); return }
        #expect(state.selfId == "U1" && state.openItems.map(\.id) == [item(20).id])
    }

    @Test func aFailingSaveShowsInTheStatus() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        // The state file's folder can be read but not written: the load finds no file, every save fails.
        let folder = dir.file("locked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let fetcher = StubFetcher()
        fetcher.result = [item(10)]
        let source = LiveSource(endpoint: testEndpoint, fetcher: fetcher,
                                stateFile: StateFile(url: folder.appendingPathComponent("state.json")),
                                whoami: { ("U1", "Ada Quill") }, login: {}, openURL: { _ in })
        try await source.pollOnce()
        await source.flushSaves()
        #expect(source.status == .error(LiveSource.saveFailed))
        #expect(source.rows.count == 1)  // the list goes on in memory
    }

    @Test func aStateFileThatCannotBeReadIsNeverOverwritten() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        // The path's folder is a plain file: reading fails with something other than "no file".
        try Data().write(to: dir.file("blocked"))
        let fetcher = StubFetcher()
        fetcher.result = [item(10)]
        let source = LiveSource(endpoint: testEndpoint, fetcher: fetcher,
                                stateFile: StateFile(url: dir.file("blocked/state.json")),
                                whoami: { ("U1", "Ada Quill") }, login: {}, openURL: { _ in })
        try await source.pollOnce()
        await source.flushSaves()
        #expect(source.status == .error(LiveSource.loadFailed))
    }

    @Test func aNewerStateFileIsLeftAloneAndReported() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let newer = Data(#"{"version": 4, "future": true}"#.utf8)
        try newer.write(to: dir.file("state.json"))
        let fetcher = StubFetcher()
        fetcher.result = [item(10)]
        let source = makeSource(fetcher, dir)
        try await source.pollOnce()
        source.markAddressed(item(10).id)
        await source.flushSaves()
        #expect(source.status == .error(LiveSource.newerVersion))
        #expect(try Data(contentsOf: dir.file("state.json")) == newer)
    }

    @Test func aClosedSourceNeverWrites() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.result = [item(10)]
        let source = makeSource(fetcher, dir)
        await source.loadSaved()
        source.close()
        try await source.pollOnce()
        await source.flushSaves()
        try await Task.sleep(for: .milliseconds(20))
        #expect(!FileManager.default.fileExists(atPath: dir.file("state.json").path))
    }

    @Test func marksAConversationAndUndoes() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.result = [dm(10), dm(20), item(15)]
        let source = makeSource(fetcher, dir)
        try await source.pollOnce()
        #expect(source.rows.map(\.id) == ["dm:D1", item(15).id])
        source.markAddressed("dm:D1")
        #expect(source.rows.map(\.id) == [item(15).id])
        source.undoLastAddressed()
        #expect(source.rows.first?.count == 2)
        await source.flushSaves()
        guard case .loaded(let state) = await saved(dir) else { Issue.record("not saved"); return }
        #expect(state.dmAddressedUpTo.isEmpty)
    }

    @Test func signedOutStopsPolling() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.error = GatewayError.signedOut
        let source = makeSource(fetcher, dir)
        await #expect(throws: GatewayError.signedOut) { try await source.pollOnce() }
        source.start()
        for _ in 0..<100 where source.status != .signedOut { try await Task.sleep(for: .milliseconds(10)) }
        #expect(source.status == .signedOut)
    }

    @Test func signsInOnlyWhenAsked() async throws {
        let logins = Counter(), opened = Counter()
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.error = GatewayError.slackAuthorization(URL(string: "https://slack.example/approve")!)
        let source = LiveSource(endpoint: testEndpoint, fetcher: fetcher, stateFile: StateFile(url: dir.file("state.json")),
                                signedIn: false, whoami: { ("U1", "Ada Quill") }, login: { logins.bump() },
                                openURL: { _ in opened.bump() })
        source.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(logins.value == 0 && opened.value == 0)
        #expect(source.status == .signedOut && source.canSignIn)

        // The click signs in; the approval page right after it opens once, by itself.
        await source.signIn()
        #expect(logins.value == 1)
        for _ in 0..<100 where opened.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(opened.value == 1)
        source.stop()
    }

    @Test func signsInAutomaticallyOncePerSignedOutEpisode() async throws {
        let logins = Counter()
        let dir = TempDir()
        defer { dir.remove() }
        let source = LiveSource(endpoint: testEndpoint, fetcher: StubFetcher(), stateFile: StateFile(url: dir.file("state.json")),
                                signedIn: false, whoami: { ("U1", "Ada Quill") },
                                login: { logins.bump(); throw GatewayError.signedOut },
                                openURL: { _ in }, autoSignIn: true)
        source.start()
        for _ in 0..<100 where logins.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(logins.value == 1)

        // The automatic attempt failed; starting again doesn't reopen it, only a click does.
        source.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(logins.value == 1 && source.canSignIn)
        await source.signIn()
        #expect(logins.value == 2)
        source.stop()
    }
}
