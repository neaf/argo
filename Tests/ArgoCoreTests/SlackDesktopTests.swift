import Foundation
import Testing
@testable import ArgoCore

/// A fictional `root-state.json` with two workspaces.
let twoWorkspaces = Data("""
    { "settings": { "x": 1 },
      "workspaces": { "TAAA111": { "id": "TAAA111", "domain": "acme-north", "name": "Acme North" },
                      "TBBB222": { "id": "TBBB222", "domain": "acme-south" } } }
    """.utf8)

@Suite struct SlackDesktopTests {
    @Test func picksTheWorkspaceOfThePermalink() {
        #expect(SlackDesktop.teamId(fromRootState: twoWorkspaces, permalinkHost: "acme-south.slack.com") == "TBBB222")
        #expect(SlackDesktop.teamId(fromRootState: twoWorkspaces, permalinkHost: "other.slack.com") == nil)
        let one = Data(#"{"workspaces":{"TCCC333":{"id":"TCCC333","domain":"solo"}}}"#.utf8)
        #expect(SlackDesktop.teamId(fromRootState: one, permalinkHost: nil) == "TCCC333")
        let array = Data(#"{"workspaces":[{"id":"EDDD444","domain":"grid"},{"id":"X1","domain":"skip"}]}"#.utf8)
        #expect(SlackDesktop.teamId(fromRootState: array, permalinkHost: nil) == "EDDD444")
        #expect(SlackDesktop.teamId(fromRootState: Data("nope".utf8), permalinkHost: nil) == nil)
    }

    @Test func buildsAppLinksWithTeamAndThread() {
        let permalink = URL(string: "https://acme-north.slack.com/archives/C1/p100")!
        let reply = Item(channelId: "C1", channelName: "#c", ts: "200.000100", threadTs: "100.000000",
                         kind: .threadMention, authorId: "U2", authorName: "Lars Vane", participants: [],
                         date: Date(), text: "hi", permalink: permalink)
        #expect(SlackDesktop.url(for: reply, teamId: "TAAA111", slackAppInstalled: true)?.absoluteString
            == "slack://channel?team=TAAA111&id=C1&message=200.000100&thread_ts=100.000000")
        #expect(SlackDesktop.url(for: dm(30), teamId: "TAAA111", slackAppInstalled: true)?.absoluteString
            == "slack://channel?team=TAAA111&id=D1&message=30.000000")
        #expect(SlackDesktop.url(for: reply, teamId: nil, slackAppInstalled: true) == permalink)
        #expect(SlackDesktop.url(for: reply, teamId: "TAAA111", slackAppInstalled: false) == permalink)
    }

    @Test func rootStateLivesUnderTheGivenHome() throws {
        let home = TempDir("argo-home")
        defer { home.remove() }
        #expect(SlackDesktop.readRootState(home: home.url) == nil)
        let url = SlackDesktop.rootStateURL(home: home.url)
        #expect(url.path.hasSuffix("/Library/Application Support/Slack/storage/root-state.json"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try twoWorkspaces.write(to: url)
        #expect(SlackDesktop.readRootState(home: home.url) == twoWorkspaces)
    }
}

@MainActor @Suite struct TeamIdTests {
    func source(_ fetcher: StubFetcher, _ dir: TempDir, reads: Counter, file: Data?) -> ConnectionSession {
        ConnectionSession(endpoint: testEndpoint, fetcher: fetcher, stateFile: StateFile(url: dir.file("state.json")),
                          whoami: { ("U1", "Ada Quill") }, login: {}, openURL: { _ in },
                          readSlackDesktopState: { reads.bump(); return file })
    }

    func mention(_ ts: Double, host: String) -> Item {
        Item(channelId: "C1", channelName: "#c", ts: String(format: "%.6f", ts), threadTs: nil, kind: .channelMention,
             authorId: "U2", authorName: "Lars Vane", participants: [], date: Date(timeIntervalSince1970: ts),
             text: "hi", permalink: URL(string: "https://\(host)/archives/C1/p\(Int(ts))"))
    }

    /// No Slack desktop app: the file is looked for once, not on every poll.
    @Test func readOnceWhileTheFileIsMissing() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let reads = Counter()
        let fetcher = StubFetcher()
        fetcher.result = [mention(10, host: "acme-south.slack.com")]
        let live = source(fetcher, dir, reads: reads, file: nil)
        for _ in 0..<3 { try await live.pollOnce() }
        #expect(reads.value == 1)
        #expect(live.snapshot.teamId == nil)
    }

    /// The file read once still serves later polls: the workspace is matched once a permalink arrives.
    @Test func matchesTheWorkspaceWhenAPermalinkArrives() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let reads = Counter()
        let fetcher = StubFetcher()
        let live = source(fetcher, dir, reads: reads, file: twoWorkspaces)
        try await live.pollOnce()
        #expect(live.snapshot.teamId == nil)  // two workspaces, no permalink yet
        fetcher.result = [mention(20, host: "acme-south.slack.com")]
        try await live.pollOnce()
        #expect(live.snapshot.teamId == "TBBB222")
        try await live.pollOnce()
        #expect(reads.value == 1)
        await live.flushSaves()
        guard case .loaded(let saved) = await StateFile(url: dir.file("state.json"))
            .load(owner: ConnectionOwner(endpoint: testEndpoint)) else { Issue.record("no saved list"); return }
        #expect(saved.teamId == "TBBB222")
    }
}
