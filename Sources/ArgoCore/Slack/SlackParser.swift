import Foundation

/// One message as the gateway's detailed search format describes it, before Argo's rules.
public struct SearchHit: Equatable, Sendable {
    public var channelId: String
    public var channelName: String?      // "#backend" for channels, nil for DMs
    public var isDM: Bool                // "Channel: DM" / group DM
    public var participants: [(name: String, id: String)]
    public var authorId: String
    public var authorName: String
    public var isBot: Bool
    public var ts: String
    public var permalink: URL?
    public var text: String

    public static func == (a: SearchHit, b: SearchHit) -> Bool {
        a.channelId == b.channelId && a.ts == b.ts && a.authorId == b.authorId && a.text == b.text
            && a.participants.map(\.id) == b.participants.map(\.id) && a.isBot == b.isBot
    }

    /// `thread_ts` from the permalink query (the format has no thread field).
    public var threadTs: String? {
        guard let permalink, let comps = URLComponents(url: permalink, resolvingAgainstBaseURL: false) else { return nil }
        return comps.queryItems?.first(where: { $0.name == "thread_ts" })?.value
    }
}

public struct SearchPage: Sendable {
    public var hits: [SearchHit]
    public var nextCursor: String?
}

/// The only code that knows the gateway's text format. Every function is pure.
public enum SlackParser {
    public static let truncationMarker = "--- TRUNCATED ---"

    /// Unwraps a `portal_codemode_execute` result whose script returned a Slack tool's content
    /// array: execute text → JSON content array → inner JSON object (`results`, `pagination_info`, …).
    public static func unwrapExecuteResult(_ text: String) throws -> [String: Any] {
        if text.contains(truncationMarker) { throw SlackFormatError.truncated }
        guard let outer = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) else {
            throw SlackFormatError.unexpected("execute result is not JSON")
        }
        var inner: String
        switch outer {
        case let content as [[String: Any]]:
            inner = content.compactMap { $0["text"] as? String }.joined()
        case let object as [String: Any]:
            if let content = object["content"] as? [[String: Any]] {
                inner = content.compactMap { $0["text"] as? String }.joined()
            } else {
                return object
            }
        case let string as String:
            inner = string
        default:
            throw SlackFormatError.unexpected("execute result has an unknown shape")
        }
        if inner.contains(truncationMarker) { throw SlackFormatError.truncated }
        guard let object = try? JSONSerialization.jsonObject(with: Data(inner.utf8)) as? [String: Any] else {
            // Slack tools answer errors in plain text.
            throw SlackFormatError.slackError(String(inner.prefix(300)))
        }
        return object
    }

    public static func parseSearch(_ executeText: String) throws -> SearchPage {
        let object = try unwrapExecuteResult(executeText)
        guard let results = object["results"] as? String else { throw SlackFormatError.unexpected("no results field") }
        let pagination = object["pagination_info"] as? String ?? ""
        return SearchPage(hits: parseResults(results), nextCursor: cursor(in: pagination))
    }

    /// Splits "### Result n of m" blocks and reads each.
    public static func parseResults(_ results: String) -> [SearchHit] {
        let lines = results.components(separatedBy: "\n")
        var blocks: [[String]] = []
        for line in lines {
            if line.hasPrefix("### Result ") { blocks.append([]) } else if !blocks.isEmpty { blocks[blocks.count - 1].append(line) }
        }
        return blocks.compactMap(parseBlock)
    }

    static func parseBlock(_ lines: [String]) -> SearchHit? {
        var channelId: String?, channelName: String?, isDM = false
        var participants: [(String, String)] = []
        var authorId: String?, authorName = "", isBot = false
        var ts: String?, permalink: URL?
        var textLines: [String] = []
        var inText = false

        for line in lines {
            if inText {
                if line.hasPrefix("Context before:") || line.hasPrefix("Context after:") || line == "---" {
                    inText = false
                    continue
                }
                textLines.append(line)
                continue
            }
            if let rest = line.value(after: "Channel: ") {
                if let m = rest.firstMatch(of: #/^(.*?) \(ID: ([A-Z0-9]+)\)\s*$/#) {
                    let name = String(m.1)
                    channelId = String(m.2)
                    // Group DMs may surface as "#mpdm-a--b--c-1" channels.
                    if name.hasPrefix("#") && !name.hasPrefix("#mpdm-") { channelName = name } else { isDM = true }
                }
            } else if let rest = line.value(after: "Participants: ") {
                participants = rest.matches(of: #/(.+?) \(ID: ([A-Z0-9]+)\)(?:, |\s*$)/#).map {
                    (String($0.1), String($0.2))
                }
            } else if let rest = line.value(after: "From: ") {
                if let m = rest.firstMatch(of: #/^(.*?)(?: <[^>]*>)? \(ID: ([A-Z0-9]+)\)\s*(\[BOT\])?/#) {
                    authorName = String(m.1)
                    authorId = String(m.2)
                    isBot = m.3 != nil
                }
            } else if let rest = line.value(after: "Message_ts: ") {
                ts = rest.trimmingCharacters(in: .whitespaces)
            } else if let rest = line.value(after: "Permalink: ") {
                if let m = rest.firstMatch(of: #/\((https?://[^)\s]+)\)/#) { permalink = URL(string: String(m.1)) }
                else { permalink = URL(string: rest.trimmingCharacters(in: .whitespaces)) }
            } else if let rest = line.value(after: "Text:") {
                inText = true
                let first = rest.trimmingCharacters(in: .whitespaces)
                if !first.isEmpty { textLines.append(first) }
            }
        }
        guard let channelId, let authorId, let ts else { return nil }
        if !participants.isEmpty { isDM = true; channelName = nil }
        while let last = textLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { textLines.removeLast() }
        let text = textLines.map(unquote).joined(separator: "\n")
        return SearchHit(channelId: channelId, channelName: channelName, isDM: isDM,
                         participants: participants.map { (name: $0.0, id: $0.1) },
                         authorId: authorId, authorName: authorName, isBot: isBot, ts: ts,
                         permalink: permalink, text: text)
    }

    static func unquote(_ line: String) -> String {
        if line.hasPrefix("> ") { return String(line.dropFirst(2)) }
        if line.hasPrefix(">") { return String(line.dropFirst()) }
        return line
    }

    /// The next-page cursor lives only inside a sentence of `pagination_info`, in backticks in
    /// the captured answers. An unquoted word after "cursor" counts only when it is not a plain
    /// lowercase word, so a sentence like "use the cursor parameter" gives no cursor.
    public static func cursor(in pagination: String) -> String? {
        let quoted = #/cursor[^A-Za-z0-9`"']{0,20}[`"']([A-Za-z0-9_\-+/=]{6,})[`"']/#.ignoresCase()
        if let m = pagination.firstMatch(of: quoted) { return String(m.1) }
        let bare = #/cursor[^A-Za-z0-9]{1,20}([A-Za-z0-9_\-+/=]{6,})/#.ignoresCase()
        if let m = pagination.firstMatch(of: bare), m.1.contains(where: { !("a"..."z").contains($0) }) {
            return String(m.1)
        }
        return nil
    }

    /// Display name and id from `slack_read_user_profile` (detailed).
    /// `{"result": "User ID: U…\nUsername: …\nDisplay Name: …\nReal Name: …\n…"}`
    public static func parseProfile(_ executeText: String) throws -> (id: String, name: String) {
        let object = try unwrapExecuteResult(executeText)
        guard let text = object["result"] as? String else { throw SlackFormatError.unexpected("no result field in profile") }
        var fields: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let colon = line.range(of: ": ") else { continue }
            fields[String(line[..<colon.lowerBound])] = line[colon.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        guard let id = fields["User ID"], !id.isEmpty else { throw SlackFormatError.unexpected("no user id in profile") }
        let name = [fields["Display Name"], fields["Real Name"], fields["Username"]]
            .compactMap { $0 }.first { !$0.isEmpty } ?? id
        return (id, name)
    }
}

public enum SlackFormatError: Error, Equatable, CustomStringConvertible {
    case truncated
    case unexpected(String)
    case slackError(String)

    public var description: String {
        switch self {
        case .truncated: "gateway truncated the result"
        case .unexpected(let m): "unexpected result format: \(m)"
        case .slackError(let m): "Slack error: \(m)"
        }
    }
}

extension String {
    func value(after prefix: String) -> Substring? {
        hasPrefix(prefix) ? dropFirst(prefix.count) : nil
    }
}

extension Substring {
    func value(after prefix: String) -> Substring? {
        hasPrefix(prefix) ? dropFirst(prefix.count) : nil
    }
}
