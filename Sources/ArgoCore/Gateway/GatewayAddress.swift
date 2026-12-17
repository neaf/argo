import Foundation

/// What the person typed or pasted into the address field.
public enum GatewayAddress {
    /// A full address or a bare host name; `https://` is added when missing. Nil when it can't
    /// be an address (spaces, no host, another scheme).
    public static func parse(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(where: \.isWhitespace) else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard var comps = URLComponents(string: s), let scheme = comps.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = comps.host, host.contains(".") || host == "localhost"
        else { return nil }
        comps.scheme = scheme
        comps.host = host.lowercased()
        comps.fragment = nil
        return comps.url
    }

    /// The host as people read it, for messages ("Can't reach …").
    public static func host(of text: String) -> String {
        parse(text)?.host ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
