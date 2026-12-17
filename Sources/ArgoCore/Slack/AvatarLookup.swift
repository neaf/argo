import Foundation

/// The `slack_search_users` call for profile photos and the reading of its result
/// (docs/Slack through the gateway.md "Profile photos").
public enum AvatarLookup {
    public static let tool = "slack_search_users"

    /// One lookup's outcome. `failed` (the call rejected, or no answer for it) is retried at the
    /// next refresh; only `none` is cached as "no photo".
    public enum Result: Equatable, Sendable {
        case photo(URL)
        case none
        case failed
    }

    /// A plain id finds nothing; the `<@U…>` form in both fields finds the one user.
    static func arguments(_ id: String) -> [String: JSONValue] {
        ["keywords": [.string("<@\(id)>")], "natural_language_query": .string("<@\(id)>"),
         "response_format": "detailed"]
    }

    /// Reads the batch script's result: an array in call order, each the tool's content array or
    /// null (that lookup rejected, e.g. `user_not_found` or a rate limit). Every id gets a result.
    public static func parse(_ executeText: String, ids: [String]) throws -> [String: Result] {
        if executeText.contains(SlackParser.truncationMarker) { throw SlackFormatError.truncated }
        guard var outer = try? JSONSerialization.jsonObject(with: Data(executeText.utf8), options: [.fragmentsAllowed])
        else { throw SlackFormatError.unexpected("avatar result is not JSON") }
        // Tolerate a result wrapped once more in a content array or a JSON string.
        if !(outer is [Any]) {
            let inner = strings(in: outer).joined()
            guard let again = try? JSONSerialization.jsonObject(with: Data(inner.utf8), options: [.fragmentsAllowed]),
                  again is [Any] else { throw SlackFormatError.unexpected("avatar result is not an array") }
            outer = again
        }
        let results = outer as! [Any]
        var out: [String: Result] = [:]
        for (i, id) in ids.enumerated() {
            guard i < results.count, !(results[i] is NSNull) else { out[id] = Result.failed; continue }
            let text = strings(in: results[i]).joined(separator: "\n")
            out[id] = photoURL(in: text, userId: id).flatMap { sized($0) }.map(Result.photo) ?? Result.none
        }
        return out
    }

    /// The `Profile Pic: [Photo](…)` link of this user's `### Result` block: the one whose
    /// `User ID:` is exactly `userId`, so another person's photo is never taken for theirs. An
    /// answer with no `User ID:` line at all holds one user, the one asked for.
    static func photoURL(in text: String, userId: String) -> URL? {
        let text = text.replacingOccurrences(of: "\\/", with: "/")
        let scope: Substring
        if let block = text.split(separator: "### Result").first(where: { names($0, userId) }) {
            scope = block
        } else if !text.contains("User ID:") {
            scope = Substring(text)
        } else {
            return nil
        }
        let labelled = #/Profile Pic:\s*\[[^\]]*\]\((https://[^)\s"\\]+)\)/#
        let bare = #/https://avatars\.slack-edge\.com/[^)\s"\\]+/#
        if let m = scope.firstMatch(of: labelled) { return URL(string: String(m.output.1)) }
        if let m = scope.firstMatch(of: bare) { return URL(string: String(m.output)) }
        return nil
    }

    /// Whether `block` has a `User ID:` line for exactly `userId` (`U1` is not `U12`).
    private static func names(_ block: Substring, _ userId: String) -> Bool {
        let pattern = "User ID:\\s*" + NSRegularExpression.escapedPattern(for: userId) + "(?![A-Za-z0-9])"
        guard let regex = try? Regex(pattern) else { return false }
        return block.firstMatch(of: regex) != nil
    }

    /// The 72 px version of a Slack avatar URL (never `_original`). Other hosts (Gravatar
    /// defaults for people without a photo) give nil: the initials show instead.
    public static func sized(_ url: URL, size: Int = 72) -> URL? {
        guard let host = url.host, host.hasSuffix("slack-edge.com") else { return nil }
        let s = url.absoluteString
        guard let m = s.firstMatch(of: #/_(original|\d+)\.([A-Za-z0-9]+)$/#) else { return nil }
        return URL(string: s.replacingCharacters(in: m.range, with: "_\(size).\(m.output.2)"))
    }

    /// Every string inside a JSON value, depth first.
    static func strings(in value: Any) -> [String] {
        switch value {
        case let s as String: [s]
        case let a as [Any]: a.flatMap(strings)
        case let d as [String: Any]: d.keys.sorted().flatMap { strings(in: d[$0]!) }
        default: []
        }
    }
}
