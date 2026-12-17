import Foundation
import Testing
@testable import ArgoCore

func item(_ ts: Double, channel: String = "C1", kind: ItemKind = .channelMention) -> Item {
    Item(channelId: channel, channelName: "#c", ts: String(format: "%.6f", ts), threadTs: nil, kind: kind,
         authorId: "U2", authorName: "Lars Vane", participants: [], date: Date(timeIntervalSince1970: ts),
         text: "hi", permalink: nil)
}

final class StubFetcher: ItemFetching, @unchecked Sendable {
    private let lock = NSLock()
    var result: [Item] = []
    var error: Error?
    private(set) var afters: [Int] = []

    func fetchItems(selfId: String, after: Int) async throws -> [Item] {
        try lock.withLock {
            afters.append(after)
            if let error { throw error }
            return result
        }
    }
}

@Suite struct StateTests {
    @Test func mergeDedupesAndSortsOldestFirst() {
        var state = ArgoState()
        let added = state.merge([item(30), item(10), item(30)])
        #expect(added.count == 2)
        #expect(state.openItems.map(\.date.timeIntervalSince1970) == [10, 30])
        #expect(state.merge([item(10), item(20)]).count == 1)
        #expect(state.openItems.count == 3)
    }

    @Test func addressedItemsAreNotResurrected() {
        var state = ArgoState()
        state.merge([item(10), item(20)])
        let gone = state.markAddressed(item(10).id)
        #expect(gone?.items.map(\.ts) == [item(10).ts])
        state.merge([item(10), item(20)])
        #expect(state.openItems.map(\.id) == [item(20).id])
        state.restore(gone!)
        #expect(state.openItems.map(\.id) == [item(10).id, item(20).id])
        #expect(state.addressed.isEmpty)
    }

    @Test func pruneKeepsRecentAddressedIds() {
        var state = ArgoState()
        state.merge([item(10), item(1_000_000)])
        _ = state.markAddressed(item(10).id)
        _ = state.markAddressed(item(1_000_000).id)
        state.watermark = Date(timeIntervalSince1970: 1_000_000)
        state.pruneAddressed()
        #expect(Array(state.addressed.keys) == [item(1_000_000).id])
    }

    @Test func storeRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("argo-test-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = Store(url: url)
        #expect(store.load() == ArgoState())
        var state = ArgoState()
        state.merge([item(10)])
        state.watermark = Date(timeIntervalSince1970: 10)
        state.selfId = "U1"
        try store.save(state)
        #expect(store.load() == state)
    }

    @Test func pollerUsesOverlapAndAdvancesWatermark() async throws {
        let fetcher = StubFetcher()
        fetcher.result = [item(500), item(400), item(500)]
        let poller = Poller(fetcher: fetcher)
        let result = try await poller.poll(selfId: "U1", watermark: Date(timeIntervalSince1970: 1000))
        #expect(fetcher.afters == [880])
        #expect(result.items.count == 2)
        // Older items than the watermark never move it back.
        #expect(result.watermark == Date(timeIntervalSince1970: 1000))

        fetcher.result = [item(2000.5)]
        let next = try await poller.poll(selfId: "U1", watermark: result.watermark)
        #expect(next.watermark == Date(timeIntervalSince1970: 2000.5))
    }

    @Test func firstRunLooksBack24Hours() async throws {
        let fetcher = StubFetcher()
        let now = Date(timeIntervalSince1970: 100_000)
        let result = try await Poller(fetcher: fetcher).poll(selfId: "U1", watermark: nil, now: now)
        #expect(fetcher.afters == [100_000 - 86_400 - 120])
        #expect(result.watermark == Date(timeIntervalSince1970: 100_000 - 86_400))
    }

    @Test func backoffGrowsAndCaps() {
        #expect(Poller.delay(afterFailures: 0) == 60)
        #expect(Poller.delay(afterFailures: 1) == 120)
        #expect(Poller.delay(afterFailures: 2) == 240)
        #expect(Poller.delay(afterFailures: 4) == 900)
        #expect(Poller.delay(afterFailures: 20) == 900)
    }
}

@MainActor @Suite struct LiveSourceTests {
    func makeSource(_ fetcher: StubFetcher) -> (LiveSource, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("argo-test-\(UUID().uuidString)/state.json")
        let source = LiveSource(fetcher: fetcher, store: Store(url: url),
                                whoami: { ("U1", "Ada Quill") }, login: {}, openURL: { _ in })
        return (source, url)
    }

    @Test func pollMarkUndoAndPersist() async throws {
        let fetcher = StubFetcher()
        fetcher.result = [item(20), item(10)]
        let (source, url) = makeSource(fetcher)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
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

        let reloaded = Store(url: url).load()
        #expect(reloaded.openItems.count == 2)
        #expect(reloaded.selfId == "U1")
    }

    @Test func signedOutStopsPolling() async throws {
        let fetcher = StubFetcher()
        fetcher.error = GatewayError.signedOut
        let (source, url) = makeSource(fetcher)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        await #expect(throws: GatewayError.signedOut) { try await source.pollOnce() }
        source.start()
        for _ in 0..<100 where source.status != .signedOut { try await Task.sleep(for: .milliseconds(10)) }
        #expect(source.status == .signedOut)
    }

    @Test func signsInOnlyWhenAsked() async throws {
        let logins = Counter(), opened = Counter()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("argo-test-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let fetcher = StubFetcher()
        fetcher.error = GatewayError.slackAuthorization(URL(string: "https://slack.example/approve")!)
        let source = LiveSource(fetcher: fetcher, store: Store(url: url), signedIn: false,
                                whoami: { ("U1", "Ada Quill") }, login: { logins.bump() },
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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("argo-test-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let source = LiveSource(fetcher: StubFetcher(), store: Store(url: url), signedIn: false,
                                whoami: { ("U1", "Ada Quill") },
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

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func bump() { lock.withLock { count += 1 } }
}
