import Foundation

/// What the person typed or pasted into the address field (docs/MCP gateway.md "Address rules").
public enum GatewayAddress {
    /// A full address or a bare host name; `https://` is added when missing. Nil when it can't
    /// be an address (spaces, no host, another scheme), when it is plain `http` to any host but
    /// `localhost` (the bearer token would travel in clear text), or when it carries a user or
    /// password part (a secret that would be saved in `connection.json` and shown in setup).
    public static func parse(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(where: \.isWhitespace) else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard var comps = URLComponents(string: s), let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), host.contains(".") || host == "localhost",
              scheme == "https" || (scheme == "http" && host == "localhost"),
              comps.user == nil, comps.password == nil
        else { return nil }
        comps.scheme = scheme
        comps.host = host
        comps.fragment = nil
        return comps.url
    }
}
