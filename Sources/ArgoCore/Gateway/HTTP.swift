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

public enum GatewayError: Error, Equatable, Sendable, CustomStringConvertible {
    case signedOut
    case http(Int, String)
    case rpc(Int, String)
    case tool(String)
    case invalidResponse(String)
    case oauth(String)
    case forbiddenCode(String)
    case slackAuthorization(URL)
    /// No answer from the browser sign-in in time (the page was closed, or never finished).
    case signInTimedOut

    public var description: String {
        switch self {
        case .signedOut: "signed out"
        case .http(let code, let body): "HTTP \(code): \(body.prefix(200))"
        case .rpc(let code, let msg): "JSON-RPC \(code): \(msg)"
        case .tool(let msg): "tool error: \(msg.prefix(300))"
        case .invalidResponse(let msg): "invalid response: \(msg)"
        case .oauth(let msg): "OAuth: \(msg)"
        case .forbiddenCode(let msg): "refused code-mode script: \(msg)"
        case .slackAuthorization(let url): "Slack needs a sign-in in the browser: \(url.host ?? "")"
        case .signInTimedOut: "timed out waiting for the browser sign-in"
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
