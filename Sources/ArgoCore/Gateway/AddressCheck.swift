import Foundation

/// What an address answered before sign-in.
public enum AddressCheckResult: Equatable, Sendable {
    /// An MCP server that asks for an OAuth sign-in Argo can do; the URL is the MCP endpoint.
    case ok(URL)
    /// No answer: a typo, no network, or the host is down.
    case unreachable
    /// The host answered, but not as an MCP server with a sign-in Argo can use.
    case notMCP
}

/// Checks a typed address before any sign-in (docs/MCP gateway.md "Address check before sign-in").
public enum AddressCheck {
    /// The address must answer an unauthenticated MCP `initialize` with 401 and a Bearer
    /// challenge, publish OAuth metadata (protected resource, then authorization server) and
    /// allow client registration. A bare host also tries `/mcp`, the usual path.
    public static func check(_ address: URL, transport: HTTPTransport = URLSessionTransport()) async -> AddressCheckResult {
        var candidates = [address]
        if address.path.isEmpty || address.path == "/" {
            candidates.append(OAuthClient.origin(of: address).appendingPathComponent("mcp"))
        }
        var answered = false
        for url in candidates {
            switch await probe(url, transport: transport) {
            case .ok(let endpoint): return .ok(endpoint)
            case .notMCP: answered = true
            case .unreachable: break
            }
        }
        return answered ? .notMCP : .unreachable
    }

    static func probe(_ url: URL, transport: HTTPTransport) async -> AddressCheckResult {
        var request = URLRequest.gateway(url, method: "POST", timeout: RequestTimeout.addressCheck)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": MCPClient.initializeParams,
        ])
        guard let (_, response) = try? await transport.send(request) else { return .unreachable }
        let challenge = response.value(forHTTPHeaderField: "WWW-Authenticate") ?? ""
        guard response.statusCode == 401, challenge.lowercased().hasPrefix("bearer") else { return .notMCP }
        // A throwaway client: the check reads metadata only and never stores a login.
        let auth = OAuthClient(resource: url, transport: transport, vault: LoginVault(backend: MemoryBackend()))
        // The host already answered as an MCP server: a metadata request that gets no answer
        // means the network went away, not that this is some other server.
        do {
            guard let meta = try await auth.publishedMetadata(), meta.registrationEndpoint != nil else { return .notMCP }
        } catch {
            return .unreachable
        }
        return .ok(url)
    }
}
