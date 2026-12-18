import Foundation
import Testing
@testable import ArgoCore

private let gatewayA = URL(string: "https://a.example/mcp")!
private let gatewayB = URL(string: "https://b.example/mcp")!

/// The lists a manager made, in order. Launch lists read from a `StubFetcher` per endpoint and
/// poll every few milliseconds; a list on setup's candidate gateway reads through it and pauses
/// an hour after each poll.
@MainActor final class Lists {
    let dir: TempDir
    let vault: LoginVault
    var made: [ConnectionSession] = []
    var fetchers: [URL: StubFetcher] = [:]
    /// The Slack user the next launch-style list's whoami answers.
    var user = "U1"

    init(_ dir: TempDir, _ vault: LoginVault) {
        self.dir = dir
        self.vault = vault
    }

    func fetcher(_ endpoint: URL) -> StubFetcher {
        if let known = fetchers[endpoint] { return known }
        let made = StubFetcher()
        fetchers[endpoint] = made
        return made
    }

    func make(_ endpoint: URL, _ candidate: Gateway?) -> ManagedSession {
        let file = StateFile(url: dir.file("state.json"))
        let session: ConnectionSession
        if let candidate {
            session = ConnectionSession(gateway: candidate, stateFile: file, avatarDirectory: nil, openURL: { _ in },
                                        autoSignIn: false, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
        } else {
            let vault = self.vault, user = self.user
            session = ConnectionSession(endpoint: endpoint, fetcher: fetcher(endpoint), stateFile: file,
                                        hasLogin: { (try? await vault.load(endpoint)) != nil },
                                        whoami: { (user, "Ada Quill") }, login: {}, openURL: { _ in },
                                        sleep: { _ in try? await Task.sleep(for: .milliseconds(5)) })
        }
        made.append(session)
        return session
    }

    /// How many reads a launch list made so far.
    func reads(_ endpoint: URL) -> Int { fetcher(endpoint).afters(.mentions).count }
}

@MainActor @Suite struct ConnectionManagerTests {
    func manager(_ lists: Lists, _ connections: ConnectionFile,
                 _ backend: @escaping @MainActor () -> SetupBackend) -> ConnectionManager {
        ConnectionManager(connections: connections, vault: lists.vault, makeBackend: backend,
                          makeSession: { lists.make($0, $1) })
    }

    /// A sign-in that saves `endpoint`'s login as the browser would.
    func savingSignIn(_ vault: LoginVault) -> @Sendable (URL, @escaping @Sendable () async -> Void) async throws -> Void {
        { endpoint, beforeSave in
            await beforeSave()
            try await vault.save(sampleCredentials(access: "new", resource: endpoint))
        }
    }

    /// Waits until a list has read again, so it is still polling.
    func keepsPolling(_ lists: Lists, _ endpoint: URL) async -> Bool {
        let before = lists.reads(endpoint)
        for _ in 0..<200 where lists.reads(endpoint) <= before { try? await Task.sleep(for: .milliseconds(5)) }
        return lists.reads(endpoint) > before
    }

    /// Quit right after a row is marked addressed: shutdown returns only once that is saved, and
    /// the manager starts nothing afterwards.
    @Test func shutdownFinishesThePendingSave() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let vault = try await memoryVault(sampleCredentials(resource: gatewayA))
        let connections = ConnectionFile(url: dir.file("connection.json"))
        try connections.save(.gateway(gatewayA))
        let lists = Lists(dir, vault)
        lists.fetcher(gatewayA).result = [item(10), item(20)]
        let manager = manager(lists, connections) { ScriptedBackend() }
        manager.launch()
        let session = try #require(manager.session)
        for _ in 0..<200 where session.snapshot.rows.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.snapshot.rows.count == 2)

        session.markAddressed(item(10).id)
        await manager.shutdown()

        guard case .loaded(let saved) = await StateFile(url: dir.file("state.json"))
            .load(owner: ConnectionOwner(endpoint: gatewayA, userId: "U1")) else { Issue.record("not saved"); return }
        #expect(saved.openItems.map(\.id) == [item(20).id])
        #expect(saved.addressed[item(10).id] != nil)
        manager.launch()
        manager.changeConnection()
        #expect(lists.made.count == 1 && manager.setup == nil)
    }

    /// During Change connection the old list keeps polling with its own login; Cancel at any
    /// step ends setup, leaves that list and its login, and deletes the candidate's login.
    @Test func cancelAtAnyStepKeepsTheOldListAndDropsTheCandidate() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let vault = try await memoryVault(sampleCredentials(resource: gatewayA))
        let connections = ConnectionFile(url: dir.file("connection.json"))
        try connections.save(.gateway(gatewayA))
        let lists = Lists(dir, vault)
        lists.fetcher(gatewayA).result = [dm(1_700_000_000)]
        let waiting: @Sendable (URL, @escaping @Sendable () async -> Void) async throws -> Void = { _, _ in
            try await Task.sleep(for: .seconds(3600))
        }
        let cases: [(SetupFlow.Stage, ScriptedBackend)] = [
            (.browser, ScriptedBackend(onSignIn: waiting)),
            (.timedOut, ScriptedBackend(onSignIn: { _, _ in throw GatewayError.signInTimedOut })),
            (.approval, ScriptedBackend(onSignIn: savingSignIn(vault),
                                        onSlack: { _ in .needsApproval(URL(string: "https://slack.example/ok")!) },
                                        onAnswers: { _ in false })),
            (.noSlack, ScriptedBackend(onSignIn: savingSignIn(vault), onSlack: { _ in .noSlack })),
            (.confirmNewList(openCount: 1, oldHost: "a.example"), ScriptedBackend(onSignIn: savingSignIn(vault))),
        ]
        let next = Who("0")  // the case whose backend the next setup gets
        let manager = manager(lists, connections) { cases[Int(next.id)!].1 }
        manager.launch()
        let old = try #require(lists.made.first)
        #expect(await keepsPolling(lists, gatewayA))

        for (i, (stage, _)) in cases.enumerated() {
            next.id = String(i)
            manager.changeConnection()
            let flow = try #require(manager.setup)
            flow.keychainPause = .zero
            #expect(flow.snapshot.isChange && flow.snapshot.address == gatewayA.absoluteString)
            flow.setAddress(gatewayB.absoluteString)
            flow.submit()
            await waitFor(flow, stage)
            #expect(flow.snapshot.stage == stage)
            #expect(await keepsPolling(lists, gatewayA), "\(stage)")

            manager.cancelSetup()
            #expect(manager.setup == nil)
            await manager.settle()
            #expect(manager.session === old, "\(stage)")
            #expect(try await vault.load(gatewayB) == nil, "\(stage)")
            #expect(try await vault.load(gatewayA) != nil, "\(stage)")
            #expect(try connections.load() == .gateway(gatewayA))
            #expect(await keepsPolling(lists, gatewayA), "\(stage)")
        }
        #expect(lists.made.count == 1)
        await old.close()
    }

    /// Another gateway while rows wait: the confirm step comes first and nothing is saved until
    /// the person agrees. Then the old list closes, its login goes and the new list starts.
    @Test func connectWithOpenItemsConfirmsFirst() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let vault = try await memoryVault(sampleCredentials(resource: gatewayA))
        let connections = ConnectionFile(url: dir.file("connection.json"))
        try connections.save(.gateway(gatewayA))
        let lists = Lists(dir, vault)
        lists.fetcher(gatewayA).result = [dm(1_700_000_000), item(1_700_000_100)]
        let manager = manager(lists, connections) { ScriptedBackend(onSignIn: self.savingSignIn(vault)) }
        manager.launch()
        let old = try #require(lists.made.first)
        await eventually { old.snapshot.rows.count == 2 }

        manager.changeConnection()
        let flow = try #require(manager.setup)
        flow.keychainPause = .zero
        flow.setAddress(gatewayB.absoluteString)
        flow.submit()
        await waitFor(flow, .confirmNewList(openCount: 2, oldHost: "a.example"))
        #expect(flow.snapshot.stage == .confirmNewList(openCount: 2, oldHost: "a.example"))
        #expect(try connections.load() == .gateway(gatewayA))
        #expect(manager.session === old)

        flow.confirmNewList()
        await waitFor(flow, .found)
        #expect(flow.snapshot.stage == .found)
        #expect(try connections.load() == .gateway(gatewayB))
        let new = try #require(lists.made.last)
        #expect(manager.session === new && new !== old)
        #expect(new.owner.endpoint == gatewayB)
        await manager.settle()
        #expect(try await vault.load(gatewayA) == nil)
        #expect(try await vault.load(gatewayB) != nil)
        let reads = lists.reads(gatewayA)
        try await Task.sleep(for: .milliseconds(40))
        #expect(lists.reads(gatewayA) == reads)  // the old list stopped for good

        manager.finishSetup()
        #expect(manager.setup == nil)
        await new.close()
        // The switch ended the old connection: its list is deleted, nothing is set aside.
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.url.path)
        #expect(!names.contains { $0.hasPrefix("state.set-aside") })
        let state = try? Data(contentsOf: dir.file("state.json"))
        #expect(state.map { !String(decoding: $0, as: UTF8.self).contains("a.example") } ?? true)
    }

    /// Change connection to another Slack user on the same gateway: once the new list learns who
    /// signed in, the old user's list is deleted.
    @Test func switchingToAnotherSlackUserDeletesTheOldList() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let vault = try await memoryVault(sampleCredentials(resource: gatewayA))
        let connections = ConnectionFile(url: dir.file("connection.json"))
        try connections.save(.gateway(gatewayA))
        let lists = Lists(dir, vault)
        lists.fetcher(gatewayA).result = [dm(1_700_000_000)]
        let manager = manager(lists, connections) {
            ScriptedBackend(onSignIn: self.savingSignIn(vault), onWhoami: { _ in ("U7", "Bo Reed") })
        }
        manager.launch()
        let old = try #require(lists.made.first)
        await eventually { old.snapshot.rows.count == 1 }

        // Cancel at the confirm step keeps everything.
        manager.changeConnection()
        var flow = try #require(manager.setup)
        flow.keychainPause = .zero
        flow.setAddress(gatewayA.absoluteString)
        flow.submit()
        await waitFor(flow, .confirmNewList(openCount: 1, oldHost: "a.example"))
        #expect(flow.snapshot.stage == .confirmNewList(openCount: 1, oldHost: "a.example"))
        manager.cancelSetup()
        #expect(manager.session === old && old.snapshot.rows.count == 1)
        #expect(lists.made.count == 1)

        // Confirmed: the new list learns it is U7 and deletes U1's list.
        lists.user = "U7"
        lists.fetcher(gatewayA).result = []
        manager.changeConnection()
        flow = try #require(manager.setup)
        flow.keychainPause = .zero
        flow.setAddress(gatewayA.absoluteString)
        flow.submit()
        await waitFor(flow, .confirmNewList(openCount: 1, oldHost: "a.example"))
        flow.confirmNewList()
        await waitFor(flow, .found)
        let new = try #require(lists.made.last)
        #expect(new !== old)
        await eventually { new.snapshot.problem == .listReplaced }
        #expect(new.snapshot.rows.isEmpty && new.snapshot.problem == .listReplaced)
        await new.close()
        guard case .loaded(let state) = await StateFile(url: dir.file("state.json"))
            .load(owner: ConnectionOwner(endpoint: gatewayA, userId: "U7")) else { Issue.record("not saved"); return }
        #expect(state.selfId == "U7" && state.openItems.isEmpty)
        #expect(try await vault.load(gatewayA) != nil)  // the login is the new user's
    }

    /// `connection.json` cannot be written: setup says so and the old list goes on with its login.
    @Test func aFailingConnectionWriteKeepsTheOldList() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let vault = try await memoryVault(sampleCredentials(resource: gatewayA))
        let connections = ConnectionFile(url: dir.file("connection.json"))
        try connections.save(.gateway(gatewayA))
        let lists = Lists(dir, vault)
        let manager = manager(lists, connections) { ScriptedBackend(onSignIn: self.savingSignIn(vault)) }
        manager.launch()
        let old = try #require(lists.made.first)
        // A folder where the file goes: the write fails.
        try FileManager.default.removeItem(at: connections.url)
        try FileManager.default.createDirectory(at: connections.url, withIntermediateDirectories: false)

        manager.changeConnection()
        let flow = try #require(manager.setup)
        flow.keychainPause = .zero
        flow.setAddress(gatewayB.absoluteString)
        flow.submit()
        for _ in 0..<200 where flow.snapshot.problem == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(flow.snapshot.stage == .connect)
        #expect(flow.snapshot.problem == .message(.connectionNotSaved))
        #expect(manager.session === old && lists.made.count == 1)
        #expect(await keepsPolling(lists, gatewayA))
        #expect(try await vault.load(gatewayA) != nil)

        manager.cancelSetup()
        await manager.settle()
        #expect(try await vault.load(gatewayB) == nil)
        await old.close()
    }

    /// The new list goes on in setup's MCP session: one `initialize` in all, though setup and
    /// the list each asked Slack who is signed in.
    @Test func theNewListUsesTheCandidateGateway() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let vault = try await memoryVault(sampleCredentials(resource: gatewayA))
        let connections = ConnectionFile(url: dir.file("connection.json"))
        try connections.save(.gateway(gatewayA))
        let transport = try portalWithProfile()
        let live = LiveSetupBackend(vault: vault, home: dir.url, transport: transport, openURL: { _ in })
        let lists = Lists(dir, vault)
        let manager = manager(lists, connections) {
            ScriptedBackend(onCheck: { _ in .ok(gatewayB) }, onSignIn: self.savingSignIn(vault),
                            onSlack: { try await live.slackAccess($0) }, onAnswers: { await live.slackAnswers($0) },
                            onWhoami: { try await live.whoami($0) }, onGateway: { await live.gateway($0) })
        }
        manager.launch()
        let old = try #require(lists.made.first)

        manager.changeConnection()
        let flow = try #require(manager.setup)
        flow.keychainPause = .zero
        flow.setAddress(gatewayB.absoluteString)
        flow.submit()
        await waitFor(flow, .found)
        #expect(flow.snapshot.stage == .found)
        #expect(flow.snapshot.signedInAs == "Ada Quill")
        let new = try #require(lists.made.last)
        #expect(new !== old && manager.session === new)
        await eventually { profileCalls(transport) >= 2 }
        #expect(profileCalls(transport) >= 2)
        #expect(methods(transport).filter { $0 == "initialize" }.count == 1)
        await manager.settle()
        #expect(try await vault.load(gatewayA) == nil)
        await new.close()
    }

    /// First open with a login and no connection fills the address in; an unreadable
    /// `connection.json` opens setup with its sentence and is left as it is.
    @Test func firstSetupPrefillsAndAnUnreadableConnectionIsSaid() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let vault = try await memoryVault(sampleCredentials(resource: gatewayB))
        let connections = ConnectionFile(url: dir.file("connection.json"))
        let lists = Lists(dir, vault)
        let fresh = manager(lists, connections) { ScriptedBackend() }
        fresh.launch()
        await fresh.settle()
        let flow = try #require(fresh.setup)
        #expect(!flow.snapshot.isChange && flow.snapshot.address == gatewayB.absoluteString)
        #expect(lists.made.isEmpty)
        fresh.cancelSetup()  // first setup: back to the address, setup stays
        #expect(fresh.setup === flow)

        try Data("{\"compa".utf8).write(to: connections.url)
        let damaged = manager(lists, connections) { ScriptedBackend() }
        damaged.launch()
        await damaged.settle()
        #expect(damaged.setup?.snapshot.problem == .message(.connectionUnreadable))
        // The login left by the unfinished setup still fills the field.
        #expect(damaged.setup?.snapshot.address == gatewayB.absoluteString)
        #expect(try Data(contentsOf: connections.url) == Data("{\"compa".utf8))
    }

    /// First setup that signed in to a gateway without Slack, then found another: the unused
    /// login goes once the new list starts.
    @Test func firstSetupDeletesTheLoginsItDidNotUse() async throws {
        let dir = TempDir()
        defer { dir.remove() }
        let vault = try await memoryVault()
        let connections = ConnectionFile(url: dir.file("connection.json"))
        let lists = Lists(dir, vault)
        let manager = manager(lists, connections) {
            ScriptedBackend(onSignIn: self.savingSignIn(vault), onSlack: { $0 == gatewayA ? .noSlack : .ready })
        }
        manager.launch()
        let flow = try #require(manager.setup)
        flow.keychainPause = .zero
        flow.setAddress(gatewayA.absoluteString)
        flow.submit()
        await waitFor(flow, .noSlack)
        flow.changeConnection()
        flow.setAddress(gatewayB.absoluteString)
        flow.submit()
        await waitFor(flow, .found)
        #expect(try connections.load() == .gateway(gatewayB))
        await manager.settle()
        #expect(try await vault.load(gatewayA) == nil)
        #expect(try await vault.load(gatewayB) != nil)
        manager.finishSetup()
        await manager.session?.close()
    }
}

/// A code-mode portal for `gatewayB` that lists Slack as on and answers every execute with the
/// profile fixture.
private func portalWithProfile() throws -> StubTransport {
    let profile = try fixture("profile")
    return StubTransport { req in
        guard req.url?.path == "/mcp", req.value(forHTTPHeaderField: "Authorization") != nil else {
            return (404, [:], Data())
        }
        let body = bodyJSON(req)
        let id = body["id"] ?? 0
        let params = body["params"] as? [String: Any]
        let ok = { (result: Any) in (200, ["Content-Type": "application/json"], json(["jsonrpc": "2.0", "id": id, "result": result])) }
        switch body["method"] as? String {
        case "initialize": return ok(["protocolVersion": MCPClient.protocolVersion])
        case "tools/list": return ok(["tools": [["name": PortalTools.listServers], ["name": PortalTools.execute]]])
        case "tools/call":
            let text = params?["name"] as? String == PortalTools.listServers ? serverListEnabled : profile
            return ok(["content": [["type": "text", "text": text]]])
        default: return (202, [:], Data())
        }
    }
}

private func methods(_ transport: StubTransport) -> [String] {
    transport.recorded.compactMap { bodyJSON($0)["method"] as? String }
}

/// Execute calls whose script reads the profile.
private func profileCalls(_ transport: StubTransport) -> Int {
    transport.recorded.filter { request in
        guard let params = bodyJSON(request)["params"] as? [String: Any],
              params["name"] as? String == PortalTools.execute,
              let code = (params["arguments"] as? [String: Any])?["code"] as? String else { return false }
        return code.contains("read_user_profile")
    }.count
}
