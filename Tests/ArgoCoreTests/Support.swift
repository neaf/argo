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

func sampleCredentials(access: String = "access-1", refresh: String? = "refresh-1", expiresAt: Date? = nil) -> Credentials {
    Credentials(clientId: "client-1", redirectURI: "http://127.0.0.1:1/callback",
                tokenEndpoint: URL(string: "https://gw.example/token")!, accessToken: access,
                refreshToken: refresh, expiresAt: expiresAt)
}

/// Tool stub for SlackClient: answers by tool name, records the code-mode scripts.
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
