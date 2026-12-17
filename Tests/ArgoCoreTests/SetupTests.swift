import Foundation
import Testing
@testable import ArgoCore

/// What a flow asked the manager to connect, and what it answers.
@MainActor final class ConnectCalls {
    var calls: [(endpoint: URL, userId: String?, confirmed: Bool)] = []
    var answer: (Bool) -> SetupFlow.ConnectOutcome = { _ in .connected }
    var connect: SetupFlow.Connect {
        { [self] endpoint, userId, confirmed in
            calls.append((endpoint, userId, confirmed))
            return answer(confirmed)
        }
    }
}

@MainActor @Suite struct SetupFlowTests {
    func backend(_ log: Log, check: AddressCheckResult = .ok(mcpURL), signIn: Error? = nil,
                 slack: SlackAccessResult = .ready) -> ScriptedBackend {
        ScriptedBackend(
            onCheck: { _ in log.add("check"); return check },
            onSignIn: { _, beforeSave in
                log.add("browser")
                if let signIn { throw signIn }
                await beforeSave()
                log.add("saved")
            },
            onSlack: { _ in log.add("slack"); return slack },
            onAnswers: { _ in log.add("answers"); return true },
            onOpen: { log.add("open \($0.host ?? "")") })
    }

    func flow(_ backend: SetupBackend, _ calls: ConnectCalls = ConnectCalls()) -> SetupFlow {
        let flow = SetupFlow(backend: backend, connect: calls.connect)
        flow.keychainPause = .zero
        flow.approvalInterval = .milliseconds(1)
        return flow
    }

    @Test func foundAddressFillsTheFieldAndChecks() async throws {
        let found = [URL(string: "https://mcp-gateway.northwind.example/mcp")!]
        let checked = Log()
        let backend = ScriptedBackend(onCheck: { checked.add($0.absoluteString); return .unreachable },
                                      onSuggestions: { found })
        let flow = SetupFlow(backend: backend, connect: { _, _, _ in .connected })
        for _ in 0..<100 where flow.snapshot.found.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(flow.snapshot.suggestions == found)
        flow.use(found[0])
        #expect(flow.snapshot.address == found[0].absoluteString)
        #expect(flow.snapshot.suggestions.isEmpty)  // the one in the field is not offered again
        for _ in 0..<100 where flow.snapshot.stage != .connect || flow.snapshot.problem == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(checked.all == [found[0].absoluteString])
        #expect(flow.snapshot.problem == .message(.unreachable(host: "mcp-gateway.northwind.example")))
    }

    @Test func opensWithAProblemAlreadyShown() {
        let flow = SetupFlow(backend: backend(Log()), connect: ConnectCalls().connect,
                             problem: .message(.connectionUnreadable))
        #expect(flow.snapshot.stage == .connect)
        #expect(flow.snapshot.problem == .message(.connectionUnreadable))
        #expect(UserMessage.connectionUnreadable.text == "Argo can't read its saved connection.")
    }

    @Test func walksFromAddressToResult() async throws {
        let log = Log()
        let calls = ConnectCalls()
        let flow = flow(backend(log, slack: .needsApproval(URL(string: "https://slack.example/ok")!)), calls)
        flow.setAddress("gw.example/mcp")
        var stages: [SetupFlow.Stage] = []
        flow.onChange = { if stages.last != flow.snapshot.stage { stages.append(flow.snapshot.stage) } }
        flow.submit()
        await waitFor(flow, .found)
        #expect(stages.drop { $0 == .connect } == [.checking, .browser, .saving, .slack, .approval, .found])
        #expect(log.all == ["check", "browser", "saved", "slack", "open slack.example", "answers"])
        #expect(calls.calls.map(\.endpoint) == [mcpURL] && calls.calls.map(\.userId) == ["U1"])
        #expect(flow.snapshot.signedInAs == "Ada Quill")
        #expect(flow.signedIn == [mcpURL])
    }

    @Test func failuresKeepTheAddressAndSayWhat() async throws {
        let log = Log()
        let calls = ConnectCalls()
        let bad = flow(backend(log, check: .unreachable), calls)
        bad.setAddress("https://typo.example/mcp")
        bad.submit()
        for _ in 0..<200 where bad.snapshot.problem == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(bad.snapshot.problem == .message(.unreachable(host: "typo.example")))
        #expect(bad.snapshot.address == "https://typo.example/mcp")

        let notMCP = flow(backend(log, check: .notMCP), calls)
        notMCP.setAddress("https://www.example")
        notMCP.submit()
        for _ in 0..<200 where notMCP.snapshot.problem == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(notMCP.snapshot.problem == .message(.notMCP))

        let invalid = flow(backend(log), calls)
        invalid.setAddress("two words")
        invalid.submit()
        #expect(invalid.snapshot.problem == .invalid && invalid.snapshot.stage == .connect)

        let closed = flow(backend(log, signIn: GatewayError.signInTimedOut), calls)
        closed.setAddress("gw.example")
        closed.submit()
        await waitFor(closed, .timedOut)
        #expect(closed.snapshot.stage == .timedOut)

        let noSlack = flow(backend(log, slack: .noSlack), calls)
        noSlack.setAddress("gw.example")
        noSlack.submit()
        await waitFor(noSlack, .noSlack)
        #expect(noSlack.snapshot.stage == .noSlack)
        #expect(calls.calls.isEmpty)  // nothing saved until Slack answers
    }

    /// Server bodies and error dumps never reach the card: each failure is one plain sentence.
    @Test func connectErrorsArePlainSentences() async throws {
        let body = "<html>internal server trouble</html>"
        let signIn = flow(backend(Log(), signIn: GatewayError.http(500, body)))
        signIn.setAddress("gw.example")
        signIn.submit()
        for _ in 0..<200 where signIn.snapshot.problem == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(signIn.snapshot.problem == .message(.signInFailed))

        var failing = backend(Log())
        failing.onSlack = { _ in throw GatewayError.http(502, body) }
        let slack = flow(failing)
        slack.setAddress("gw.example")
        slack.submit()
        for _ in 0..<200 where slack.snapshot.problem == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(slack.snapshot.problem == .message(.slackUnreachable))
        for problem in [signIn.snapshot.problem, slack.snapshot.problem] {
            guard case .message(let message)? = problem else { Issue.record("no message"); continue }
            #expect(!message.text.contains("trouble") && !message.text.contains("HTTP"))
        }
    }

    /// After Slack's approval wait runs out, Check again asks Slack once more with the login
    /// setup has: no new browser sign-in.
    @Test func checkAgainAfterTheApprovalTimeoutSkipsTheSignIn() async throws {
        let log = Log()
        let approved = Who("no")
        var scripted = backend(log, slack: .needsApproval(URL(string: "https://slack.example/ok")!))
        scripted.onAnswers = { _ in log.add("answers"); return approved.id == "yes" }
        let calls = ConnectCalls()
        let flow = flow(scripted, calls)
        flow.approvalTimeout = .milliseconds(30)
        flow.setAddress("gw.example/mcp")
        flow.submit()
        await waitFor(flow, .approvalTimedOut)
        #expect(flow.snapshot.stage == .approvalTimedOut)
        #expect(flow.snapshot.step == 1 && flow.snapshot.progress.first?.mark == .done)
        let asked = log.count("answers")

        approved.id = "yes"
        flow.checkAgain()
        await waitFor(flow, .found)
        #expect(flow.snapshot.stage == .found)
        #expect(log.count("browser") == 1 && log.count("slack") == 1)
        #expect(log.count("answers") == asked + 1)
        #expect(calls.calls.count == 1)
    }

    /// The manager asks first: the flow shows the confirm step, then connects as confirmed.
    @Test func confirmStepThenConnect() async throws {
        let calls = ConnectCalls()
        calls.answer = { confirmed in confirmed ? .connected : .confirmFirst(openCount: 3, oldHost: "old.example") }
        let flow = flow(backend(Log()), calls)
        flow.setAddress("gw.example/mcp")
        flow.submit()
        await waitFor(flow, .confirmNewList(openCount: 3, oldHost: "old.example"))
        #expect(flow.snapshot.stage == .confirmNewList(openCount: 3, oldHost: "old.example"))
        #expect(flow.snapshot.step == 2)
        flow.confirmNewList()
        await waitFor(flow, .found)
        #expect(calls.calls.map(\.confirmed) == [false, true])
    }

    @Test func aConnectionThatCannotBeSavedIsShown() async throws {
        let calls = ConnectCalls()
        calls.answer = { _ in .failed(.connectionNotSaved) }
        let flow = flow(backend(Log()), calls)
        flow.setAddress("gw.example/mcp")
        flow.submit()
        for _ in 0..<200 where flow.snapshot.problem == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(flow.snapshot.stage == .connect)
        #expect(flow.snapshot.problem == .message(.connectionNotSaved))
    }

    /// A prefill only fills an empty field with no problem shown.
    @Test func prefillLeavesATypedAddress() {
        let empty = flow(backend(Log()))
        empty.prefill(mcpURL)
        #expect(empty.snapshot.address == mcpURL.absoluteString)
        let typed = flow(backend(Log()))
        typed.setAddress("other.example")
        typed.prefill(mcpURL)
        #expect(typed.snapshot.address == "other.example")
    }
}
