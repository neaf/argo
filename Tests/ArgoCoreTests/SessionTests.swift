import Foundation
import Testing
@testable import ArgoCore

/// A fetcher whose reads wait until the test opens its gate (a poll in flight).
final class BlockingFetcher: ItemFetching, @unchecked Sendable {
    let gate = Gate()
    let calls = Counter()
    let items: [Item]

    init(items: [Item]) { self.items = items }

    func read(_ query: SlackQuery, selfId: String, after: Int) async throws -> QueryRead {
        calls.bump()
        await gate.wait()
        let mine = items.filter { $0.isDirect == (query == .dms) }
        return QueryRead(items: mine, complete: true, newest: mine.map(\.date).max(), hits: mine.count, pages: 1)
    }
}

/// A Slack user id the test can change between polls.
final class Who: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String
    init(_ id: String) { value = id }
    var id: String {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Records the poll loop's pauses; each pause then lasts until the loop is cancelled.
final class Pauses: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [TimeInterval] = []
    var all: [TimeInterval] { lock.withLock { list } }
    var sleep: @Sendable (TimeInterval) async -> Void {
        { [self] seconds in
            lock.withLock { list.append(seconds) }
            try? await Task.sleep(for: .seconds(3600))
        }
    }
}

/// Waits up to about a second for `condition`.
@MainActor func eventually(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
}

@MainActor @Suite struct SessionTests {
    func makeSession(_ fetcher: ItemFetching, _ dir: TempDir, user: String = "U1",
                     now: @escaping @Sendable () -> Date = Date.init) -> ConnectionSession {
        ConnectionSession(endpoint: testEndpoint, fetcher: fetcher, stateFile: StateFile(url: dir.file("state.json"), now: now),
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
        let session = makeSession(fetcher, dir)
        var changes = 0
        session.onChange = { changes += 1 }

        try await session.pollOnce()
        #expect(session.snapshot.rows.map(\.last.ts) == [item(10).ts, item(20).ts])
        if case .ok = session.snapshot.status {} else { Issue.record("status should be ok, got \(session.snapshot.status)") }
        #expect(session.snapshot.selfName == "Ada Quill" && session.snapshot.lastCheck != nil)

        session.markAddressed(item(10).id)
        #expect(session.snapshot.rows.map(\.last.ts) == [item(20).ts])
        try await session.pollOnce()
        #expect(session.snapshot.rows.count == 1)

        session.undoLastAddressed()
        #expect(session.snapshot.rows.count == 2)
        session.undoLastAddressed()   // only one level of undo
        #expect(session.snapshot.rows.count == 2)
        #expect(changes >= 4)

        await session.flushSaves()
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
        let session = makeSession(fetcher, dir, now: { clock.now })
        try await session.pollOnce()
        #expect(session.snapshot.rows.count == 3)

        clock.now = clock.now.addingTimeInterval(60)
        fetcher.reads = [:]
        try await session.pollOnce()
        // Mentions continue from their newest read hit; DMs from the first poll's start.
        #expect(fetcher.afters(.mentions) == [1_000_000 - 86_400 - 120, 950_500 - 120])
        #expect(fetcher.afters(.dms) == [1_000_000 - 86_400 - 120, 1_000_000 - 120])

        await session.flushSaves()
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
        let session = makeSession(fetcher, dir)
        await session.loadSaved()
        #expect(session.snapshot.rows.map(\.id) == [item(10).id])
    }

    @Test func anotherSlackUserStartsAFreshListAndDeletesTheOld() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        var old = ListState(owner: ConnectionOwner(endpoint: testEndpoint, userId: "U9"))
        old.merge([item(10)])
        try await StateFile(url: dir.file("state.json")).save(old)

        let fetcher = StubFetcher()
        fetcher.result = [item(20)]
        let clock = Clock(Date(timeIntervalSince1970: 5000))
        let session = makeSession(fetcher, dir, user: "U1", now: { clock.now })
        try await session.pollOnce()
        #expect(session.snapshot.rows.map(\.id) == [item(20).id])
        // The note is a problem with the list, not with Slack: the status stays ok.
        #expect(session.snapshot.problem == .listReplaced)
        #expect(session.snapshot.status == .ok(lastCheck: clock.now))
        await session.flushSaves()
        // Only the new user's list is on disk: nothing was set aside.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path) == ["state.json"])

        // The note goes after a while; the list stays the new user's.
        clock.now = clock.now.addingTimeInterval(ConnectionSession.noticeDuration + 1)
        try await session.pollOnce()
        #expect(session.snapshot.problem == nil)
        await session.flushSaves()
        guard case .loaded(let state) = await saved(dir) else { Issue.record("not saved"); return }
        #expect(state.selfId == "U1" && state.openItems.map(\.id) == [item(20).id])
    }

    /// Signing in again as someone else: whoami runs after the sign-in, the first user's list is
    /// deleted with its photos and the window shows the new user's (empty) list.
    @Test func signInAsAnotherUserDeletesTheOldList() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let who = Who("U1")
        let fetcher = StubFetcher()
        fetcher.result = [item(10)]
        let clock = Clock(Date(timeIntervalSince1970: 7000))
        let pauses = Pauses()
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: fetcher,
                                        stateFile: StateFile(url: dir.file("state.json"), now: { clock.now }),
                                        whoami: { (who.id, "Ada Quill") }, login: {}, openURL: { _ in },
                                        now: { clock.now }, sleep: pauses.sleep)
        try await session.pollOnce()
        await session.flushSaves()
        #expect(session.snapshot.rows.map(\.id) == [item(10).id])

        who.id = "U2"
        fetcher.result = []
        session.signIn()
        await session.settle()
        await eventually { session.snapshot.rows.isEmpty && !pauses.all.isEmpty }
        #expect(session.snapshot.rows.isEmpty)
        #expect(session.snapshot.problem == .listReplaced)
        #expect(!FileManager.default.fileExists(atPath: dir.file("state.set-aside-7000.json").path))
        await session.close()
        guard case .loaded(let state) = await saved(dir) else { Issue.record("not saved"); return }
        #expect(state.selfId == "U2" && state.openItems.isEmpty)
    }

    /// A photo cache in `dir/avatars` holding one downloaded photo, read by the session at start.
    func cachedPhoto(_ dir: TempDir) throws -> AvatarCache {
        let folder = dir.file("avatars")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("photo".utf8).write(to: folder.appendingPathComponent("U2.jpg"))
        let checked = Int(Date().timeIntervalSince1970)
        try Data(#"{"U2":{"url":"https://avatars.example/u2_72.jpg","checked":\#(checked),"file":"U2.jpg"}}"#.utf8)
            .write(to: folder.appendingPathComponent("index.json"))
        return AvatarCache(directory: folder, lookup: { _ in [:] }, transport: StubTransport { _ in (500, [:], Data()) })
    }

    /// Setup or the first read finds another gateway's saved list: that connection ended, so its
    /// file, its photos and that gateway's login are deleted, and nothing is set aside.
    @Test func anotherGatewaysSavedListIsDeletedWithItsPhotosAndLogin() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let old = URL(string: "https://old-gw.example/mcp")!
        var saved = ListState(owner: ConnectionOwner(endpoint: old, userId: "U1"))
        saved.merge([dm(10)])
        try await StateFile(url: dir.file("state.json")).save(saved)
        let avatars = try cachedPhoto(dir)
        let deleted = Log()
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: StubFetcher(),
                                        stateFile: StateFile(url: dir.file("state.json")),
                                        hasLogin: { false }, whoami: { ("U1", "Ada Quill") }, login: {},
                                        deleteOtherLogin: { deleted.add($0.absoluteString) },
                                        openURL: { _ in }, avatars: avatars)
        session.start()
        await session.loadSaved()
        await eventually { !FileManager.default.fileExists(atPath: dir.file("avatars").path) }
        await session.settle()
        #expect(session.snapshot.rows.isEmpty && session.snapshot.photos.isEmpty)
        #expect(session.snapshot.problem == .listReplaced)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path).isEmpty)
        #expect(deleted.all == [old.absoluteString])
        await session.close()
    }

    /// Sign Out ends the connection: the login, the list, `state.json` and the photos go, and the
    /// next sign-in starts a new list.
    @Test func signOutDeletesTheListAndItsPhotos() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.result = [dm(10)]
        let logins = Counter(), loginDeletes = Counter()
        let pauses = Pauses()
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: fetcher,
                                        stateFile: StateFile(url: dir.file("state.json")),
                                        whoami: { ("U1", "Ada Quill") }, login: { logins.bump() },
                                        deleteLogin: { loginDeletes.bump() },
                                        openURL: { _ in }, avatars: try cachedPhoto(dir), sleep: pauses.sleep)
        session.start()
        await eventually { !pauses.all.isEmpty && !session.snapshot.photos.isEmpty }
        await session.flushSaves()
        #expect(session.snapshot.rows.count == 1 && session.snapshot.selfName == "Ada Quill")
        #expect(FileManager.default.fileExists(atPath: dir.file("state.json").path))

        session.signOut()
        await session.settle()
        await eventually { !FileManager.default.fileExists(atPath: dir.file("avatars").path) }
        #expect(loginDeletes.value == 1)
        #expect(session.snapshot.rows.isEmpty && session.snapshot.photos.isEmpty && session.snapshot.selfName == nil)
        #expect(session.snapshot.status == .signedOut)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.path).isEmpty)

        // Signing in again starts a new list: only what Slack reports now.
        fetcher.result = [item(20)]
        session.signIn()
        await session.settle()
        await eventually { session.snapshot.rows.count == 1 && pauses.all.count >= 2 }
        #expect(logins.value == 1)
        #expect(session.snapshot.rows.map(\.id) == [item(20).id])
        await session.close()
    }

    /// A login that expires is not the end of the connection: nothing is deleted, and the next
    /// sign-in goes on with the same list.
    @Test func anExpiredLoginKeepsTheList() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.result = [dm(10)]
        let pauses = Pauses()
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: fetcher,
                                        stateFile: StateFile(url: dir.file("state.json")),
                                        whoami: { ("U1", "Ada Quill") }, login: {},
                                        openURL: { _ in }, avatars: try cachedPhoto(dir), sleep: pauses.sleep)
        try await session.pollOnce()
        await session.flushSaves()
        let rows = session.snapshot.rows.map(\.id)

        fetcher.error = GatewayError.signedOut
        session.start()
        await eventually { session.snapshot.status == .signedOut }
        #expect(session.snapshot.status == .signedOut)
        #expect(session.snapshot.rows.count == 1)
        #expect(FileManager.default.fileExists(atPath: dir.file("avatars/U2.jpg").path))
        guard case .loaded(let kept) = await saved(dir) else { Issue.record("deleted"); return }
        #expect(kept.openItems.map(\.id) == [dm(10).id])

        fetcher.error = nil
        fetcher.result = []
        session.signIn()
        await session.settle()
        await eventually { !pauses.all.isEmpty }
        #expect(rows.count == 1 && session.snapshot.rows.map(\.id) == rows)
        #expect(session.snapshot.problem == nil)
        await session.close()
    }

    @Test func aFailingSaveShowsAsAProblem() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        // The state file's folder can be read but not written: the load finds no file, every save fails.
        let folder = dir.file("locked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let fetcher = StubFetcher()
        fetcher.result = [item(10)]
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: fetcher,
                                        stateFile: StateFile(url: folder.appendingPathComponent("state.json")),
                                        whoami: { ("U1", "Ada Quill") }, login: {}, openURL: { _ in })
        try await session.pollOnce()
        await session.flushSaves()
        #expect(session.snapshot.problem == .saveFailed)
        if case .ok = session.snapshot.status {} else { Issue.record("Slack is fine: \(session.snapshot.status)") }
        #expect(session.snapshot.rows.count == 1)  // the list goes on in memory
    }

    @Test func aStateFileThatCannotBeReadIsNeverOverwritten() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        // The path's folder is a plain file: reading fails with something other than "no file".
        try Data().write(to: dir.file("blocked"))
        let fetcher = StubFetcher()
        fetcher.result = [item(10)]
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: fetcher,
                                        stateFile: StateFile(url: dir.file("blocked/state.json")),
                                        whoami: { ("U1", "Ada Quill") }, login: {}, openURL: { _ in })
        try await session.pollOnce()
        await session.flushSaves()
        #expect(session.snapshot.problem == .loadFailed)
    }

    @Test func aNewerStateFileIsLeftAloneAndReported() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let newer = Data(#"{"version": 4, "future": true}"#.utf8)
        try newer.write(to: dir.file("state.json"))
        let fetcher = StubFetcher()
        fetcher.result = [item(10)]
        let session = makeSession(fetcher, dir)
        try await session.pollOnce()
        session.markAddressed(item(10).id)
        await session.flushSaves()
        #expect(session.snapshot.problem == .newerVersion)
        #expect(try Data(contentsOf: dir.file("state.json")) == newer)
    }

    /// A poll still waiting for Slack when `close()` runs writes nothing and calls no `onChange`
    /// when it answers.
    @Test func aPollInFlightAfterCloseChangesNothing() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = BlockingFetcher(items: [item(10)])
        let session = makeSession(fetcher, dir)
        let changes = Counter()
        session.onChange = { changes.bump() }
        session.start()
        await eventually { fetcher.calls.value > 0 }
        #expect(fetcher.calls.value == 1)
        let before = changes.value

        let closing = Task { await session.close() }
        try await Task.sleep(for: .milliseconds(20))  // close() has begun and waits for the poll
        await fetcher.gate.open()
        await closing.value

        #expect(changes.value == before)
        #expect(session.snapshot.rows.isEmpty)
        session.markAddressed(item(10).id)
        try await Task.sleep(for: .milliseconds(20))
        #expect(!FileManager.default.fileExists(atPath: dir.file("state.json").path))
    }

    /// The change made right before a close is still written, by the session that owned it.
    @Test func closeWritesTheLastChange() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.result = [item(10), item(20)]
        let session = makeSession(fetcher, dir)
        try await session.pollOnce()
        session.markAddressed(item(10).id)
        await session.close()
        guard case .loaded(let state) = await saved(dir) else { Issue.record("not saved"); return }
        #expect(state.openItems.map(\.id) == [item(20).id])
        // Revoked: a write after close is dropped.
        session.undoLastAddressed()
        await session.flushSaves()
        guard case .loaded(let again) = await saved(dir) else { Issue.record("not saved"); return }
        #expect(again.openItems.map(\.id) == [item(20).id])
    }

    @Test func marksAConversationAndUndoes() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.result = [dm(10), dm(20), item(15)]
        let session = makeSession(fetcher, dir)
        try await session.pollOnce()
        #expect(session.snapshot.rows.map(\.id) == ["dm:D1", item(15).id])
        session.markAddressed("dm:D1")
        #expect(session.snapshot.rows.map(\.id) == [item(15).id])
        session.undoLastAddressed()
        #expect(session.snapshot.rows.first?.count == 2)
        await session.flushSaves()
        guard case .loaded(let state) = await saved(dir) else { Issue.record("not saved"); return }
        #expect(state.dmAddressedUpTo.isEmpty)
    }

    @Test func signedOutStopsPolling() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.error = GatewayError.signedOut
        let session = makeSession(fetcher, dir)
        await #expect(throws: GatewayError.signedOut) { try await session.pollOnce() }
        session.start()
        await eventually { session.snapshot.status == .signedOut }
        #expect(session.snapshot.status == .signedOut && session.snapshot.canSignIn)
        await session.close()
    }

    /// Quit or a switch while the browser sign-in waits: close cancels it and waits for it.
    @Test func closeEndsARunningSignIn() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let started = Counter(), cancelled = Counter()
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: StubFetcher(),
                                        stateFile: StateFile(url: dir.file("state.json")),
                                        hasLogin: { false }, whoami: { ("U1", "Ada Quill") },
                                        login: {
                                            started.bump()
                                            do { try await Task.sleep(for: .seconds(30)) } catch { cancelled.bump(); throw error }
                                        },
                                        openURL: { _ in })
        session.start()
        await session.settle()
        session.signIn()
        await eventually { started.value > 0 }
        var changes = 0
        session.onChange = { changes += 1 }
        await session.close()
        #expect(cancelled.value == 1)
        #expect(changes == 0)
    }

    /// A photo refresh still running at close is cancelled and never calls back.
    @Test func closeEndsARunningPhotoRefresh() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let started = Counter(), cancelled = Counter()
        let avatars = AvatarCache(directory: dir.file("avatars"), lookup: { _ in
            started.bump()
            do { try await Task.sleep(for: .seconds(30)) } catch { cancelled.bump(); throw error }
            return [:]
        }, transport: StubTransport { _ in (500, [:], Data()) })
        let fetcher = StubFetcher()
        fetcher.result = [item(10)]
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: fetcher,
                                        stateFile: StateFile(url: dir.file("state.json")),
                                        whoami: { ("U1", "Ada Quill") }, login: {}, openURL: { _ in }, avatars: avatars)
        try await session.pollOnce()
        await eventually { started.value > 0 }
        var changes = 0
        session.onChange = { changes += 1 }
        await session.close()
        #expect(cancelled.value == 1)
        #expect(changes == 0)
    }

    @Test func signsInOnlyWhenAsked() async throws {
        let logins = Counter(), opened = Counter()
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.error = SlackError.slackAuthorization(URL(string: "https://slack.example/approve")!)
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: fetcher,
                                        stateFile: StateFile(url: dir.file("state.json")),
                                        hasLogin: { false }, whoami: { ("U1", "Ada Quill") }, login: { logins.bump() },
                                        openURL: { _ in opened.bump() })
        session.start()
        await session.settle()
        try await Task.sleep(for: .milliseconds(30))
        #expect(logins.value == 0 && opened.value == 0)
        #expect(session.snapshot.status == .signedOut && session.snapshot.canSignIn)

        // The click signs in; the approval page right after it opens once, by itself.
        session.signIn()
        await session.settle()
        #expect(logins.value == 1)
        await eventually { opened.value > 0 }
        #expect(opened.value == 1)
        #expect(session.snapshot.status == .error(.consentWaiting))
        // A click before the next poll reopens Slack's page; it starts no new sign-in.
        session.signIn()
        #expect(opened.value == 2 && logins.value == 1)
        await session.close()
    }

    /// Once per episode: a failed automatic sign-in is not repeated by `start()`; a successful
    /// sign-in ends the episode, so the next signed-out answer opens it once more.
    @Test func signsInAutomaticallyOncePerSignedOutEpisode() async throws {
        let logins = Counter()
        let dir = TempDir()
        defer { dir.remove() }
        let fetcher = StubFetcher()
        fetcher.error = GatewayError.signedOut
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: fetcher,
                                        stateFile: StateFile(url: dir.file("state.json")),
                                        hasLogin: { false }, whoami: { ("U1", "Ada Quill") },
                                        login: {
                                            logins.bump()
                                            if logins.value != 2 { throw GatewayError.signInTimedOut }
                                        },
                                        openURL: { _ in }, autoSignIn: true)
        session.start()
        await eventually { logins.value > 0 }
        await session.settle()
        #expect(logins.value == 1)
        #expect(session.snapshot.status == .error(.signInTimedOut) && session.snapshot.canSignIn)

        // Starting again doesn't reopen it, and doesn't poll without a login.
        session.start()
        try await Task.sleep(for: .milliseconds(30))
        #expect(logins.value == 1 && fetcher.afters(.mentions).isEmpty)

        // The click works; the gateway then says signed out: a new episode, one more automatic try.
        session.signIn()
        await eventually { logins.value == 3 }
        await session.settle()
        try await Task.sleep(for: .milliseconds(30))
        #expect(logins.value == 3)
        await session.close()
    }

    @Test func signOutNeverOpensTheBrowserByItself() async throws {
        let logins = Counter()
        let dir = TempDir()
        defer { dir.remove() }
        let session = ConnectionSession(endpoint: testEndpoint, fetcher: StubFetcher(),
                                        stateFile: StateFile(url: dir.file("state.json")),
                                        whoami: { ("U1", "Ada Quill") }, login: { logins.bump() },
                                        openURL: { _ in }, autoSignIn: true)
        session.signOut()
        session.start()
        await session.settle()
        try await Task.sleep(for: .milliseconds(30))
        #expect(session.snapshot.status == .signedOut && session.snapshot.canSignIn && logins.value == 0)
        await session.close()
    }

    /// Sign Out over the real gateway wiring: only this endpoint's login goes, polling stops, and
    /// nothing reaches the network until the user clicks Sign in.
    @Test func signOutDeletesOnlyThisEndpointsLogin() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let other = URL(string: "https://other.example/mcp")!
        let vault = try await memoryVault(sampleCredentials(), sampleCredentials(access: "other", resource: other))
        let transport = StubTransport { _ in (500, [:], Data("server trouble".utf8)) }
        let pauses = Pauses()
        let session = ConnectionSession(gateway: Gateway(endpoint: testEndpoint, vault: vault, transport: transport),
                                        stateFile: StateFile(url: dir.file("state.json")), avatarDirectory: nil,
                                        openURL: { _ in }, autoSignIn: true, sleep: pauses.sleep)
        session.start()
        await eventually { !pauses.all.isEmpty }
        #expect(!transport.recorded.isEmpty)  // it polled with the login

        session.signOut()
        await session.settle()
        #expect(try await vault.load(testEndpoint) == nil)
        #expect(try await vault.load(other)?.accessToken == "other")
        #expect(session.snapshot.status == .signedOut)

        let sent = transport.recorded.count
        session.start()
        try await Task.sleep(for: .milliseconds(30))
        #expect(transport.recorded.count == sent)  // no poll, no automatic sign-in

        session.signIn()  // the click starts a sign-in: discovery goes out
        await session.settle()
        #expect(transport.recorded.count > sent)
        #expect(session.snapshot.status == .error(.signInFailed))
        await session.close()
    }

    /// A bare 401 from the token endpoint is not a sign-out: the login stays, the poll backs off,
    /// and the sentence names no HTTP detail.
    @Test func aBare401FromTheTokenEndpointBacksOff() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let vault = try await memoryVault(sampleCredentials(expiresAt: Date(timeIntervalSinceNow: -10)))
        let transport = StubTransport { request in
            request.url?.path == "/token" ? (401, [:], Data("<html>token trouble</html>".utf8)) : (500, [:], Data())
        }
        let pauses = Pauses()
        let session = ConnectionSession(gateway: Gateway(endpoint: testEndpoint, vault: vault, transport: transport),
                                        stateFile: StateFile(url: dir.file("state.json")), avatarDirectory: nil,
                                        openURL: { _ in }, autoSignIn: true, sleep: pauses.sleep)
        session.start()
        await eventually { !pauses.all.isEmpty }
        #expect(pauses.all == [PollPlan.delay(afterFailures: 1)])
        #expect(session.snapshot.status == .error(.slackUnreachable))
        #expect(transport.recorded.map { $0.url?.path } == ["/token"])
        #expect(try await vault.load(testEndpoint) != nil)
        #expect(!UserMessage.slackUnreachable.text.contains("HTTP"))
        await session.close()
    }

    @Test func userMessagesNeverCarryServerDetail() {
        let body = "<html>internal server trouble</html>"
        let errors: [Error] = [
            GatewayError.http(500, body), GatewayError.http(401, body), GatewayError.rpc(-32000, body),
            GatewayError.tool(body), GatewayError.invalidResponse(body), GatewayError.oauth("token request failed: HTTP 401"),
            GatewayError.signedOut, GatewayError.signInTimedOut,
            SlackError.forbiddenCode(body), SlackError.noSlackServer,
            SlackError.slackAuthorization(URL(string: "https://slack.example/approve")!),
            SlackFormatError.truncated, SlackFormatError.unexpected(body), SlackFormatError.slackError(body),
            StorageError.io(body), LoginError.unreadable, URLError(.cannotFindHost), URLError(.timedOut),
            CancellationError(),
        ]
        let messages = errors.flatMap { [UserMessage(pollError: $0, host: "gw.example"),
                                         UserMessage(signInError: $0, host: "gw.example")] }
        let fixed: [UserMessage] = [.unreachable(host: "gw.example"), .noSlack, .signedOut, .slackUnreachable,
                                    .browserWaiting, .signInFailed, .signInTimedOut, .consentNeeded, .consentWaiting,
                                    .saveFailed, .loadFailed, .newerVersion, .unreadable, .listReplaced]
        for message in messages + fixed {
            #expect(!message.text.contains("HTTP") && !message.text.contains("JSON-RPC"), "\(message)")
            #expect(!message.text.contains("trouble") && !message.text.contains("<"), "\(message)")
        }
        #expect(UserMessage(pollError: GatewayError.oauth("token request failed: HTTP 401"), host: "gw.example")
            == .slackUnreachable)
        #expect(UserMessage(pollError: URLError(.cannotFindHost), host: "gw.example").text == "Can't reach gw.example.")
        #expect(UserMessage(pollError: SlackError.noSlackServer, host: "gw.example") == .noSlack)
        #expect(UserMessage(signInError: GatewayError.signInTimedOut, host: "gw.example") == .signInTimedOut)
    }
}
