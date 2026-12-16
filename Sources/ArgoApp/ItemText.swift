import AppKit
import ArgoCore
import SwiftUI

/// Turns an item's Slack text into what a row shows: a one-paragraph preview with
/// mentions highlighted, and the first code block (if any) kept verbatim.
enum SlackText {
    struct Parsed {
        let preview: AttributedString
        let code: String?
    }

    private static let codeBlock = try! NSRegularExpression(pattern: "```([\\s\\S]*?)(```|$)")
    private static let angle = try! NSRegularExpression(pattern: "<([^<>]+)>")
    private static let bold = try! NSRegularExpression(pattern: "(?<![\\w*])\\*([^*\\n]+)\\*(?![\\w*])")
    private static let space = try! NSRegularExpression(pattern: "\\s+")
    private static let tokens = try! NSRegularExpression(pattern: "`([^`]+)`|(@[\\p{L}\\p{N}._-]+)")

    static func parse(_ raw: String) -> Parsed {
        var code: String?
        var text = replace(codeBlock, in: raw) { groups in
            if code == nil {
                let body = groups[1].replacingOccurrences(of: "\t", with: "    ")
                code = body.trimmingCharacters(in: .newlines)
            }
            return " "
        }
        text = replace(angle, in: text) { groups in slackToken(groups[1]) }
        text = replace(bold, in: text) { groups in groups[1] }
        text = decodeEntities(text)
        text = replace(space, in: text) { _ in " " }.trimmingCharacters(in: .whitespaces)
        if let c = code { code = decodeEntities(c) }
        return Parsed(preview: highlight(text), code: code?.isEmpty == true ? nil : code)
    }

    /// `<@U123|sam>`, `<#C1|backend>`, `<!here>`, `<https://x|label>`.
    private static func slackToken(_ body: String) -> String {
        let parts = body.split(separator: "|", maxSplits: 1).map(String.init)
        let label = parts.count > 1 ? parts[1] : nil
        switch body.first {
        case "@": return "@" + (label ?? "someone")
        case "#": return "#" + (label ?? "channel")
        case "!":
            let name = parts[0].dropFirst().split(separator: "^").first.map(String.init) ?? ""
            return "@" + (label ?? name)
        default: return label ?? parts[0]
        }
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func highlight(_ text: String) -> AttributedString {
        var out = AttributedString()
        let ns = text as NSString
        var cursor = 0
        for m in tokens.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > cursor {
                out += AttributedString(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            }
            if m.range(at: 1).location != NSNotFound {
                var a = AttributedString(ns.substring(with: m.range(at: 1)))
                a.font = Theme.mono(12)
                a.backgroundColor = Theme.ink.opacity(0.06)
                out += a
            } else {
                var a = AttributedString(ns.substring(with: m.range(at: 2)))
                a.foregroundColor = Theme.peacock
                a.font = Theme.ui(13, .semibold)
                out += a
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length { out += AttributedString(ns.substring(from: cursor)) }
        return out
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

/// Labels for an item: its kind, where it was said, and when.
enum ItemLabels {
    static func kindName(_ kind: ItemKind) -> String {
        switch kind {
        case .dm: "Direct message"
        case .groupDM: "Group DM"
        case .channelMention: "Mention in channel"
        case .threadMention: "Mention in thread"
        }
    }

    static func channel(_ item: Item) -> String {
        let name = item.channelName ?? "channel"
        return name.hasPrefix("#") ? name : "#" + name
    }

    static func whereText(_ item: Item) -> AttributedString {
        func plain(_ s: String) -> AttributedString { AttributedString(s) }
        func ch(_ s: String) -> AttributedString {
            var a = AttributedString(s)
            a.foregroundColor = Theme.ink
            a.font = Theme.ui(11.5, .medium)
            return a
        }
        switch item.kind {
        case .dm:
            return plain("Direct message")
        case .groupDM:
            let names = item.participants.map { $0.split(separator: " ").first.map(String.init) ?? $0 }
            return names.isEmpty ? plain("Group DM") : plain("Group DM with \(names.joined(separator: ", ")) and you")
        case .channelMention:
            return plain("Mentioned you in ") + ch(channel(item))
        case .threadMention:
            return plain("Thread in ") + ch(channel(item))
        }
    }

    static func relative(_ date: Date, now: Date) -> String {
        let mins = Int(now.timeIntervalSince(date) / 60)
        if mins < 1 { return "now" }
        if mins < 60 { return "\(mins)m" }
        if mins < 24 * 60 { return "\(mins / 60)h" }
        if mins < 48 * 60 { return "Yesterday" }
        return "\(mins / 1440)d"
    }

    static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }
}

/// Opening an item in Slack. Kept in one place: the slack:// deep link needs the team id (T…),
/// and nothing Argo already fetches carries it (the permalink host is the workspace domain,
/// `cid` is the channel; the profile has only the organisation name). So this opens the https
/// permalink (Slack's web page then hands over to the desktop app).
enum SlackLink {
    static func url(for item: Item, teamId: String? = nil) -> URL? {
        if let teamId, var c = URLComponents(string: "slack://channel") {
            c.queryItems = [
                URLQueryItem(name: "team", value: teamId),
                URLQueryItem(name: "id", value: item.channelId),
                URLQueryItem(name: "message", value: item.ts),
            ]
            if let u = c.url { return u }
        }
        return item.permalink
    }

    @MainActor @discardableResult
    static func open(_ item: Item) -> Bool {
        guard let url = url(for: item) else { return false }
        return NSWorkspace.shared.open(url)
    }
}
