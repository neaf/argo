import Foundation

/// Something that runs a gateway tool and returns its text. `MCPClient` in the app, a stub in tests.
public protocol ToolCalling: Sendable {
    func callTool(_ name: String, arguments: [String: JSONValue]) async throws -> String
}

extension MCPClient: ToolCalling {}

/// MCP JSON-RPC over streamable HTTP (docs/MCP gateway.md "MCP transport"): one `initialize`
/// per session shared by every caller, then `tools/call` and `tools/list`. Handles JSON or SSE
/// responses, the `Mcp-Session-Id` header, one token refresh on 401 and one re-initialize when
/// the server drops the session (404), also while the session is being opened.
public actor MCPClient {
    public static let protocolVersion = "2025-06-18"

    /// Argo's version as `initialize` reports it. A test pins it to `CFBundleShortVersionString`
    /// in `Resources/Info.plist`; argo-probe has no bundle to read it from.
    static let clientVersion = "0.1"

    /// The `initialize` params; the address check sends the same, so Argo names itself once.
    static var initializeParams: [String: Any] {
        ["protocolVersion": protocolVersion, "capabilities": [String: Any](),
         "clientInfo": ["name": "argo", "version": clientVersion]]
    }

    /// Upper bound on `tools/list` pages, so a server that keeps offering a cursor cannot loop.
    static let maxToolPages = 20

    public let endpoint: URL
    private let transport: HTTPTransport
    private let auth: OAuthClient
    /// The open (or opening) session. Callers that arrive while it opens wait for the same task,
    /// so concurrent first calls send one `initialize`.
    private var session: Task<Void, Error>?
    private var sessionId: String?
    private var negotiatedVersion: String?
    private var nextId = 1

    public init(endpoint: URL, auth: OAuthClient, transport: HTTPTransport = URLSessionTransport()) {
        self.endpoint = endpoint
        self.auth = auth
        self.transport = transport
    }

    /// Calls a tool and returns the concatenated `text` of its content.
    public func callTool(_ name: String, arguments: [String: JSONValue]) async throws -> String {
        let result = try await call("tools/call", params: ["name": name, "arguments": JSONValue.object(arguments).foundation])
        let text = (result["content"] as? [[String: Any]] ?? [])
            .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined()
        if result["isError"] as? Bool == true { throw GatewayError.tool(text) }
        return text
    }

    /// The names in `tools/list`, every page (`nextCursor`) up to `maxToolPages`.
    public func listToolNames() async throws -> [String] {
        var names: [String] = []
        var cursor: String?
        var pages = 0
        repeat {
            let result = try await call("tools/list", params: cursor.map { ["cursor": $0] } ?? [:])
            names += (result["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            cursor = (result["nextCursor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            pages += 1
        } while cursor != nil && pages < Self.maxToolPages
        return names
    }

    /// Forgets the session; the next call opens a new one.
    public func reset() {
        session = nil
        sessionId = nil
        negotiatedVersion = nil
    }

    // MARK: Session

    /// Sends one request in the current session. When the server dropped the session, opens a
    /// new one once and sends again.
    private func call(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        let used = try await ensureSession()
        do {
            return try await request(method, params: params)
        } catch MCPSessionExpired.expired {
            if session == used { reset() }  // another caller may already have opened a new one
            let fresh = try await ensureSession()
            do {
                return try await request(method, params: params)
            } catch MCPSessionExpired.expired {
                // Also dead: the next call opens a new session instead of reusing this id.
                if session == fresh { reset() }
                throw GatewayError.http(404, "session expired again")
            }
        }
    }

    @discardableResult
    private func ensureSession() async throws -> Task<Void, Error> {
        if let session {
            try await session.value
            return session
        }
        let task = Task { try await self.openSession() }
        session = task
        do {
            try await task.value
        } catch {
            if session == task { reset() }
            throw error
        }
        return task
    }

    /// `initialize`, then `notifications/initialized`. A 404 on the notification means the server
    /// dropped the new session at once: one fresh `initialize`, then give up.
    private func openSession() async throws {
        for attempt in 1...2 {
            sessionId = nil
            negotiatedVersion = nil
            let result = try await request("initialize", params: Self.initializeParams)
            negotiatedVersion = result["protocolVersion"] as? String ?? Self.protocolVersion
            do {
                try await notify("notifications/initialized")
                return
            } catch MCPSessionExpired.expired {
                if attempt == 2 { throw GatewayError.http(404, "session expired during initialize") }
            }
        }
    }

    private enum MCPSessionExpired: Error { case expired }

    // MARK: HTTP

    private func makeRequest(body: [String: Any], token: String) throws -> URLRequest {
        var req = URLRequest.gateway(endpoint, method: "POST", timeout: RequestTimeout.mcp)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let sessionId { req.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id") }
        if let negotiatedVersion { req.setValue(negotiatedVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    /// Sends with the current token; on 401 refreshes once and retries.
    private func send(_ body: [String: Any]) async throws -> (Data, HTTPURLResponse) {
        var req = try makeRequest(body: body, token: try await auth.accessToken())
        var (data, response) = try await transport.send(req)
        if response.statusCode == 401 {
            let creds = try await auth.refresh()
            req = try makeRequest(body: body, token: creds.accessToken)
            (data, response) = try await transport.send(req)
            if response.statusCode == 401 { throw GatewayError.signedOut }
        }
        // Expired only when this request carried a session id; a 404 without one is a plain error.
        if response.statusCode == 404, req.value(forHTTPHeaderField: "Mcp-Session-Id") != nil {
            throw MCPSessionExpired.expired
        }
        if let sid = response.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionId = sid }
        return (data, response)
    }

    private func notify(_ method: String) async throws {
        let (data, response) = try await send(["jsonrpc": "2.0", "method": method])
        guard (200..<300).contains(response.statusCode) else {
            throw GatewayError.http(response.statusCode, String(decoding: data, as: UTF8.self))
        }
    }

    private func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        let id = nextId
        nextId += 1
        let (data, response) = try await send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        guard (200..<300).contains(response.statusCode) else {
            throw GatewayError.http(response.statusCode, String(decoding: data, as: UTF8.self))
        }
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        let messages: [[String: Any]]
        if contentType.contains("text/event-stream") {
            messages = SSE.events(in: data).compactMap {
                try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
            }
        } else {
            guard let obj = try? JSONSerialization.jsonObject(with: data) else {
                throw GatewayError.invalidResponse("body is not JSON")
            }
            messages = (obj as? [[String: Any]]) ?? [(obj as? [String: Any]) ?? [:]]
        }
        guard let reply = messages.first(where: { ($0["id"] as? Int) == id }) else {
            throw GatewayError.invalidResponse("no reply for request \(id)")
        }
        if let error = reply["error"] as? [String: Any] {
            throw GatewayError.rpc(error["code"] as? Int ?? 0, error["message"] as? String ?? "")
        }
        return reply["result"] as? [String: Any] ?? [:]
    }
}

enum SSE {
    /// The `data` payload of each event (multi-line data joined with newlines).
    static func events(in data: Data) -> [String] {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        var events: [String] = []
        var current: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty {
                if !current.isEmpty { events.append(current.joined(separator: "\n")) }
                current = []
            } else if line.hasPrefix("data:") {
                var value = line.dropFirst(5)
                if value.first == " " { value = value.dropFirst() }
                current.append(String(value))
            }
        }
        if !current.isEmpty { events.append(current.joined(separator: "\n")) }
        return events
    }
}
