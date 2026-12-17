import Foundation

/// MCP JSON-RPC over streamable HTTP: `initialize`, then `tools/call`.
/// Handles JSON or SSE responses, the `Mcp-Session-Id` header, one token refresh on 401
/// and one re-initialize when the server drops the session (404).
public actor MCPClient {
    public static let protocolVersion = "2025-06-18"

    public let endpoint: URL
    private let transport: HTTPTransport
    private let auth: OAuthClient
    private var sessionId: String?
    private var negotiatedVersion: String?
    private var initialized = false
    private var nextId = 1

    public init(endpoint: URL, auth: OAuthClient, transport: HTTPTransport = URLSessionTransport()) {
        self.endpoint = endpoint
        self.auth = auth
        self.transport = transport
    }

    /// Calls a tool and returns the concatenated `text` of its content.
    public func callTool(_ name: String, arguments: [String: JSONValue]) async throws -> String {
        try await ensureInitialized()
        let params: [String: Any] = ["name": name, "arguments": JSONValue.object(arguments).foundation]
        let result: [String: Any]
        do {
            result = try await request("tools/call", params: params)
        } catch MCPSessionExpired.expired {
            initialized = false
            sessionId = nil
            try await ensureInitialized()
            result = try await request("tools/call", params: params)
        }
        let text = (result["content"] as? [[String: Any]] ?? [])
            .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined()
        if result["isError"] as? Bool == true { throw GatewayError.tool(text) }
        return text
    }

    /// The names in `tools/list` (first page; the gateway's portal lists a handful).
    public func listToolNames() async throws -> [String] {
        try await ensureInitialized()
        let result: [String: Any]
        do {
            result = try await request("tools/list", params: [:])
        } catch MCPSessionExpired.expired {
            initialized = false
            sessionId = nil
            try await ensureInitialized()
            result = try await request("tools/list", params: [:])
        }
        return (result["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    }

    public func reset() {
        initialized = false
        sessionId = nil
    }

    private func ensureInitialized() async throws {
        guard !initialized else { return }
        let result = try await request("initialize", params: [
            "protocolVersion": Self.protocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": ["name": "argo", "version": "0.1"],
        ])
        negotiatedVersion = result["protocolVersion"] as? String ?? Self.protocolVersion
        initialized = true
        try await notify("notifications/initialized")
    }

    private enum MCPSessionExpired: Error { case expired }

    private func makeRequest(body: [String: Any], token: String) throws -> URLRequest {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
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
        var (data, response) = try await transport.send(makeRequest(body: body, token: try await auth.accessToken()))
        if response.statusCode == 401 {
            let creds = try await auth.refresh()
            (data, response) = try await transport.send(makeRequest(body: body, token: creds.accessToken))
            if response.statusCode == 401 { throw GatewayError.signedOut }
        }
        if response.statusCode == 404, sessionId != nil { throw MCPSessionExpired.expired }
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
