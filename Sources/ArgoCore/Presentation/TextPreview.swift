import Foundation

/// A message's text as a row shows it: one paragraph made of runs, and the first code block.
/// The view only styles the runs; all markup handling is here (docs/Slack through the gateway.md
/// "Message markup").
public struct MessagePreview: Equatable, Sendable {
    public enum Run: Equatable, Sendable {
        case plain(String)
        /// A user, group or broadcast mention, or a resolved name: drawn bold and kept whole.
        case mention(String)
        /// Inline code: drawn in mono.
        case code(String)

        public var text: String {
            switch self {
            case .plain(let s), .mention(let s), .code(let s): s
            }
        }
    }

    /// Never holds an empty run; whitespace is collapsed and trimmed.
    public var runs: [Run]
    /// The first code block, verbatim apart from tabs and entities; nil when there is none.
    public var snippet: String?

    public init(runs: [Run] = [], snippet: String? = nil) {
        self.runs = runs
        self.snippet = snippet
    }

    public var isEmpty: Bool { runs.isEmpty }
    public var text: String { runs.map(\.text).joined() }
}

public enum TextPreview {
    private static let codeBlock = try! NSRegularExpression(pattern: "```([\\s\\S]*?)(```|$)")
    private static let bold = try! NSRegularExpression(pattern: "(?<![\\w*])\\*([^*\\n]+)\\*(?![\\w*])")
    private static let angle = try! NSRegularExpression(pattern: "<([^<>]+)>")
    private static let space = try! NSRegularExpression(pattern: "\\s+")
    /// Inline code, a `<…>` token, or a bare `@handle`. A handle right after a word character is
    /// part of an email address and stays plain.
    private static let tokens = try! NSRegularExpression(
        pattern: "`([^`]+)`|<([^<>]+)>|(?<![\\p{L}\\p{N}._%+-])(@[\\p{L}\\p{N}._-]+)")

    public static func parse(_ raw: String) -> MessagePreview {
        var snippet: String?
        var text = replace(codeBlock, in: raw) { groups in
            if snippet == nil {
                snippet = groups[1].replacingOccurrences(of: "\t", with: "    ").trimmingCharacters(in: .newlines)
            }
            return " "
        }
        text = stripBold(text)

        var runs: [MessagePreview.Run] = []
        let ns = text as NSString
        var cursor = 0
        for m in tokens.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > cursor {
                runs.append(.plain(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))))
            }
            if m.range(at: 1).location != NSNotFound {
                // Inside inline code a `<…>` token still reads as its text, never as a mention.
                let body = replace(angle, in: ns.substring(with: m.range(at: 1))) { slackToken($0[1]).text }
                runs.append(.code(body))
            } else if m.range(at: 2).location != NSNotFound {
                runs.append(slackToken(ns.substring(with: m.range(at: 2))))
            } else {
                runs.append(.mention(ns.substring(with: m.range(at: 3))))
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length { runs.append(.plain(ns.substring(from: cursor))) }

        let code = snippet.map(decodeEntities)
        return MessagePreview(runs: normalize(runs), snippet: code?.isEmpty == true ? nil : code)
    }

    /// `<@U1|Ada Quill>`, `<#C1|backend>`, `<!here>`, `<!subteam^S1|@team-name>`,
    /// `<!date^1700000000^{date_short}|Dec 1>`, `<https://x|label>`.
    private static func slackToken(_ body: String) -> MessagePreview.Run {
        let parts = body.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let label = parts.count > 1 ? parts[1] : nil
        switch parts[0].first {
        case "@": return mention(label ?? "someone")
        case "#": return .plain("#" + (label ?? "channel"))
        case "!":
            let name = parts[0].dropFirst().split(separator: "^").first.map(String.init) ?? ""
            switch name {
            // A date shows the fallback text Slack sends with it.
            case "date": return .plain(label ?? "")
            // A user group arrives as `<!subteam^S…>`, with its handle only sometimes.
            case "subteam": return mention(label ?? "group")
            default: return mention(label ?? name)
            }
        default: return .plain(label ?? parts[0])
        }
    }

    /// Inline code and `<…>` tokens, whose asterisks are text, not bold markers.
    private static let literal = try! NSRegularExpression(pattern: "`[^`]+`|<[^<>]+>")
    /// Stands in for an asterisk inside `literal` while bold is stripped.
    private static let hiddenStar = "\u{E000}"

    /// Removes `*bold*` markers, leaving asterisks inside inline code and `<…>` tokens alone
    /// (`` `rm *.tmp *.log` `` keeps both). Bold may still span a mention.
    private static func stripBold(_ text: String) -> String {
        guard !text.contains(hiddenStar) else { return replace(bold, in: text) { $0[1] } }
        let masked = replace(literal, in: text) { $0[0].replacingOccurrences(of: "*", with: hiddenStar) }
        return replace(bold, in: masked) { $0[1] }.replacingOccurrences(of: hiddenStar, with: "*")
    }

    private static func mention(_ name: String) -> MessagePreview.Run {
        .mention("@" + (name.hasPrefix("@") ? String(name.dropFirst()) : name))
    }

    /// Decodes entities, collapses whitespace (also across runs), merges neighbouring plain runs
    /// and trims both ends.
    private static func normalize(_ runs: [MessagePreview.Run]) -> [MessagePreview.Run] {
        var out: [MessagePreview.Run] = []
        for run in runs {
            var t = replace(space, in: decodeEntities(run.text)) { _ in " " }
            if t.hasPrefix(" "), out.last?.text.hasSuffix(" ") == true { t.removeFirst() }
            if t.isEmpty { continue }
            switch (run, out.last) {
            case (.plain, .plain(let before)?): out[out.count - 1] = .plain(before + t)
            case (.plain, _): out.append(.plain(t))
            case (.mention, _): out.append(.mention(t))
            case (.code, _): out.append(.code(t))
            }
        }
        while let first = out.first, first.text.hasPrefix(" ") {
            out[0] = first.with(String(first.text.drop { $0 == " " }))
            if out[0].text.isEmpty { out.removeFirst() }
        }
        while let last = out.last, last.text.hasSuffix(" ") {
            var t = last.text
            while t.hasSuffix(" ") { t.removeLast() }
            out[out.count - 1] = last.with(t)
            if t.isEmpty { out.removeLast() }
        }
        return out
    }

    /// `&amp;` last, so an escaped entity (`&amp;lt;`) stays text.
    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func replace(_ re: NSRegularExpression, in s: String, _ transform: ([String]) -> String) -> String {
        let ns = s as NSString
        var out = ""
        var cursor = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            let groups = (0..<m.numberOfRanges).map { i -> String in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
            out += transform(groups)
            cursor = m.range.location + m.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }
}

extension MessagePreview.Run {
    fileprivate func with(_ text: String) -> MessagePreview.Run {
        switch self {
        case .plain: .plain(text)
        case .mention: .mention(text)
        case .code: .code(text)
        }
    }
}

/// Previews by message id, parsed once when a message first reaches the list, so drawing a row
/// again (an age tick, a fold, any parent update) never parses its text again.
public struct PreviewCache: Sendable {
    private var previews: [Item.ID: MessagePreview] = [:]
    /// How many texts were parsed; read by tests.
    private(set) var parseCount = 0

    public init() {}

    /// Parses the shown message of every row not parsed yet and forgets messages no row shows.
    public mutating func update(_ rows: [DisplayRow]) {
        var next: [Item.ID: MessagePreview] = [:]
        for row in rows {
            let item = row.last
            if let cached = previews[item.id] {
                next[item.id] = cached
            } else {
                next[item.id] = TextPreview.parse(item.text)
                parseCount += 1
            }
        }
        previews = next
    }

    /// The cached preview; a message no row shows (the tips card's sample) is parsed on the spot.
    public func preview(for item: Item) -> MessagePreview {
        previews[item.id] ?? TextPreview.parse(item.text)
    }
}
