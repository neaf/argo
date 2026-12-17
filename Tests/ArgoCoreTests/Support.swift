import Foundation
import Testing
@testable import ArgoCore

/// Fixture files hold the `portal_codemode_execute` result text exactly as the gateway returns it,
/// with every real name, text, channel and id replaced by fictional ones.
func fixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// A fixture file's bytes, for any extension.
func fixtureData(_ name: String, _ ext: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

/// A fresh folder under the system temp directory. Tests build every file path from one, never
/// from the real Application Support folder, and end with `defer { dir.remove() }` (explicit,
/// because Swift may end a value's lifetime before the end of its scope).
struct TempDir: Sendable {
    let url: URL

    init(_ label: String = "argo-test") {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

let fixtureSelfId = "UWK1DEGZD8P"

/// A fictional gateway endpoint that owns the test lists.
let testEndpoint = URL(string: "https://gw.example/mcp")!

/// A channel mention (or thread mention) at unix time `ts`, all fictional.
func item(_ ts: Double, channel: String = "C1", kind: ItemKind = .channelMention) -> Item {
    Item(channelId: channel, channelName: "#c", ts: String(format: "%.6f", ts), threadTs: nil, kind: kind,
         authorId: "U2", authorName: "Lars Vane", participants: [], date: Date(timeIntervalSince1970: ts),
         text: "hi", permalink: nil)
}

/// A DM (`D…`) or group DM (`G…`) message from `author`, all fictional.
func dm(_ ts: Double, channel: String = "D1", author: String = "U2", name: String = "Lars Vane",
        group: [(String, String)] = []) -> Item {
    Item(channelId: channel, channelName: nil, ts: String(format: "%.6f", ts), threadTs: nil,
         kind: group.isEmpty ? .dm : .groupDM, authorId: author, authorName: name,
         participants: group.map(\.1), participantIds: group.map(\.0),
         date: Date(timeIntervalSince1970: ts), text: "msg \(ts)", permalink: nil)
}

/// Query stub: by default each query reads all of `result` that belongs to it (DMs to `dms`,
/// mentions to `mentions`) in one complete page; `reads` overrides a query's answer.
final class StubFetcher: ItemFetching, @unchecked Sendable {
    private let lock = NSLock()
    var result: [Item] = []
    var reads: [SlackQuery: QueryRead] = [:]
    var error: Error?
    private var calls: [(SlackQuery, Int)] = []

    func read(_ query: SlackQuery, selfId: String, after: Int) async throws -> QueryRead {
        try lock.withLock {
            calls.append((query, after))
            if let error { throw error }
            if let read = reads[query] { return read }
            let items = result.filter { $0.isDirect == (query == .dms) }
            return QueryRead(items: items, complete: true, newest: items.map(\.date).max(), hits: items.count, pages: 1)
        }
    }

    /// The `after` values asked, per query, in order.
    func afters(_ query: SlackQuery) -> [Int] { lock.withLock { calls.filter { $0.0 == query }.map(\.1) } }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func bump() { lock.withLock { count += 1 } }
}

/// Wraps a `results` markdown string the way the gateway does.
func executeText(results: String, pagination: String = "End of results - No more pages available.\n") -> String {
    let inner = try! JSONSerialization.data(withJSONObject: ["results": results, "pagination_info": pagination])
    let outer = try! JSONSerialization.data(withJSONObject: [["type": "text", "text": String(decoding: inner, as: UTF8.self)]])
    return String(decoding: outer, as: UTF8.self)
}

/// HTTP stub: answers from a handler and records requests.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    typealias Reply = (status: Int, headers: [String: String], body: Data)
    private let lock = NSLock()
    private var handler: (URLRequest) -> Reply
    private(set) var requests: [URLRequest] = []

    init(_ handler: @escaping (URLRequest) -> Reply) { self.handler = handler }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply: Reply = lock.withLock {
            requests.append(request)
            return handler(request)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        return (reply.body, response)
    }

    var recorded: [URLRequest] { lock.withLock { requests } }
}

func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

func bodyJSON(_ request: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
}

func formBody(_ request: URLRequest) -> [String: String] {
    let text = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    var out: [String: String] = [:]
    for pair in text.split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
        if kv.count == 2 { out[kv[0]] = kv[1] }
    }
    return out
}

func sampleCredentials(access: String = "access-1", refresh: String? = "refresh-1", expiresAt: Date? = nil,
                       resource: URL = testEndpoint) -> Credentials {
    Credentials(clientId: "client-1", redirectURI: "http://127.0.0.1:1/callback",
                tokenEndpoint: URL(string: "https://\(resource.host!)/token")!, accessToken: access,
                refreshToken: refresh, expiresAt: expiresAt, resource: resource)
}

/// A vault in memory holding `logins`.
func memoryVault(_ logins: Credentials...) async throws -> LoginVault {
    let vault = LoginVault(backend: MemoryBackend())
    for login in logins { try await vault.save(login) }
    return vault
}

/// HTTP stub whose handler may wait (a slow token endpoint); records requests.
final class AsyncStubTransport: HTTPTransport, @unchecked Sendable {
    typealias Reply = StubTransport.Reply
    private let lock = NSLock()
    private let handler: @Sendable (URLRequest) async -> Reply
    private var requests: [URLRequest] = []

    init(_ handler: @escaping @Sendable (URLRequest) async -> Reply) { self.handler = handler }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        let reply = await handler(request)
        return (reply.body, HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                            headerFields: reply.headers)!)
    }

    var recorded: [URLRequest] { lock.withLock { requests } }
}

/// A one-shot signal between a test and a stub: `wait()` returns once `open()` ran.
actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

/// Tool stub for SlackReader: answers by tool name, records the code-mode scripts.
final class StubTools: ToolCalling, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (String, [String: JSONValue]) throws -> String
    private(set) var calls: [(String, [String: JSONValue])] = []

    init(_ handler: @escaping (String, [String: JSONValue]) throws -> String) { self.handler = handler }

    func callTool(_ name: String, arguments: [String: JSONValue]) async throws -> String {
        try lock.withLock {
            calls.append((name, arguments))
            return try handler(name, arguments)
        }
    }

    var scripts: [String] {
        lock.withLock { calls.compactMap { if case .string(let s)? = $0.1["code"] { s } else { nil } } }
    }
    var toolNames: [String] { lock.withLock { calls.map(\.0) } }
}

let serverListEnabled = """
    Available MCP Servers:

    - Linear MCP (linear-mcp-server): ✓ enabled
    - Slack MCP (slack-mcp): ✓ enabled

    Use portal_toggle_single_server to enable/disable a specific server.
    """

/// A settable clock for code that takes `now`.
final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ date: Date) { value = date }
    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Records the id batches a lookup was asked for.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [[String]] = []
    func add(_ ids: [String]) { lock.withLock { list.append(ids) } }
    var batches: [[String]] { lock.withLock { list } }
}

/// Lines a stub writes as it is called, in order.
final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ s: String) { lock.withLock { lines.append(s) } }
    var all: [String] { lock.withLock { lines } }
    func count(_ s: String) -> Int { all.filter { $0 == s }.count }
}

/// Setup answers from closures. The defaults: every address is a gateway, the sign-in saves at
/// once, Slack is ready and answers, the user is `U1` "Ada Quill", nothing opens, no suggestions.
struct ScriptedBackend: SetupBackend {
    var onCheck: @Sendable (URL) async -> AddressCheckResult = { .ok($0) }
    var onSignIn: @Sendable (URL, @escaping @Sendable () async -> Void) async throws -> Void = { _, save in await save() }
    var onSlack: @Sendable (URL) async throws -> SlackAccessResult = { _ in .ready }
    var onAnswers: @Sendable (URL) async -> Bool = { _ in true }
    var onWhoami: @Sendable (URL) async throws -> (id: String, name: String) = { _ in ("U1", "Ada Quill") }
    var onOpen: @Sendable (URL) -> Void = { _ in }
    var onSuggestions: @Sendable () async -> [URL] = { [] }
    var onGateway: @Sendable (URL) async -> Gateway? = { _ in nil }

    func check(_ url: URL) async -> AddressCheckResult { await onCheck(url) }
    func signIn(_ endpoint: URL, beforeSave: @escaping @Sendable () async -> Void) async throws {
        try await onSignIn(endpoint, beforeSave)
    }
    func slackAccess(_ endpoint: URL) async throws -> SlackAccessResult { try await onSlack(endpoint) }
    func slackAnswers(_ endpoint: URL) async -> Bool { await onAnswers(endpoint) }
    func whoami(_ endpoint: URL) async throws -> (id: String, name: String) { try await onWhoami(endpoint) }
    func open(_ url: URL) { onOpen(url) }
    func suggestions() async -> [URL] { await onSuggestions() }
    func gateway(_ endpoint: URL) async -> Gateway? { await onGateway(endpoint) }
}

/// Waits up to about a second for a flow to reach `stage`.
@MainActor func waitFor(_ flow: SetupFlow?, _ stage: SetupFlow.Stage) async {
    for _ in 0..<200 where flow?.snapshot.stage != stage { try? await Task.sleep(for: .milliseconds(5)) }
}
