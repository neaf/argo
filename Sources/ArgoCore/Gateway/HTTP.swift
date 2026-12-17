import Foundation

/// Minimal HTTP seam so OAuth and MCP code can be tested without a network.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GatewayError.invalidResponse("not HTTP") }
        return (data, http)
    }
}

/// How long each kind of gateway request may take. Every request in `Gateway/` is built with
/// `URLRequest.gateway`, so none falls back to URLSession's 60 s default
/// (docs/MCP gateway.md "MCP transport").
public enum RequestTimeout {
    /// The unauthenticated probe of a typed address.
    public static let addressCheck: TimeInterval = 10
    /// Discovery, client registration and token requests.
    public static let oauth: TimeInterval = 30
    /// MCP JSON-RPC requests; a Slack search through code mode can take tens of seconds.
    public static let mcp: TimeInterval = 90
}

extension URLRequest {
    /// A request to the gateway or its authorization server with an explicit timeout.
    static func gateway(_ url: URL, method: String = "GET", timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        return request
    }
}

public enum GatewayError: Error, Equatable, Sendable, CustomStringConvertible {
    // Transport and sign-in.
    case signedOut
    case http(Int, String)
    case rpc(Int, String)
    case tool(String)
    case invalidResponse(String)
    case oauth(String)
    /// No answer from the browser sign-in in time (the page was closed, or never finished).
    case signInTimedOut

    // Slack through code mode: these move to the Slack reader's own error type.
    case forbiddenCode(String)
    case slackAuthorization(URL)

    public var description: String {
        switch self {
        case .signedOut: "signed out"
        case .http(let code, let body): "HTTP \(code): \(body.prefix(200))"
        case .rpc(let code, let msg): "JSON-RPC \(code): \(msg)"
        case .tool(let msg): "tool error: \(msg.prefix(300))"
        case .invalidResponse(let msg): "invalid response: \(msg)"
        case .oauth(let msg): "OAuth: \(msg)"
        case .signInTimedOut: "timed out waiting for the browser sign-in"
        case .forbiddenCode(let msg): "refused code-mode script: \(msg)"
        case .slackAuthorization(let url): "Slack needs a sign-in in the browser: \(url.host ?? "")"
        }
    }
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

func formEncode(_ fields: [(String, String)]) -> Data {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    let body = fields.map { key, value in
        "\(key.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
    }.joined(separator: "&")
    return Data(body.utf8)
}
