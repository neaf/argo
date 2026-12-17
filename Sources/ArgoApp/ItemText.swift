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
    /// A resolved mention (`<@U…|Ada Quill>`, a group) keeps its whole name, spaces included,
    /// between these two private-use characters until `highlight` turns it into one bold run.
    private static let mentionStart: Character = "\u{E000}", mentionEnd: Character = "\u{E001}"
    private static let tokens = try! NSRegularExpression(
        pattern: "`([^`]+)`|\\x{E000}([^\\x{E000}\\x{E001}]*)\\x{E001}|(@[\\p{L}\\p{N}._-]+)")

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

    /// `<@U123|Ada Quill>`, `<#C1|backend>`, `<!here>`, `<!subteam^S1|@team-name>`, `<https://x|label>`.
    private static func slackToken(_ body: String) -> String {
        let parts = body.split(separator: "|", maxSplits: 1).map(String.init)
        let label = parts.count > 1 ? parts[1] : nil
        switch body.first {
        case "@": return mention(label ?? "someone")
        case "#": return "#" + (label ?? "channel")
        case "!":
            let name = parts[0].dropFirst().split(separator: "^").first.map(String.init) ?? ""
            // A user group arrives as `<!subteam^S…>`, with its handle only sometimes.
            return mention(label ?? (name == "subteam" ? "group" : name))
        default: return label ?? parts[0]
        }
    }

    private static func mention(_ name: String) -> String {
        let bare = name.hasPrefix("@") ? String(name.dropFirst()) : name
        return String(mentionStart) + "@" + bare + String(mentionEnd)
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
        // A marker cut off by a code span must not show.
        func plain(_ s: String) -> String { s.filter { $0 != mentionStart && $0 != mentionEnd } }
        for m in tokens.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > cursor {
                out += AttributedString(plain(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))))
            }
            if m.range(at: 1).location != NSNotFound {
                var a = AttributedString(plain(ns.substring(with: m.range(at: 1))))
                a.font = Theme.mono(11.5)
                a.backgroundColor = Theme.panel2
                out += a
            } else {
                let group = m.range(at: 2).location != NSNotFound ? 2 : 3
                var a = AttributedString(ns.substring(with: m.range(at: group)))
                a.font = Theme.ui(12.5, .bold)
                out += a
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length { out += AttributedString(plain(ns.substring(from: cursor))) }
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

/// Labels for a row: its type, who, where it was said, and when.
enum RowLabels {
    static func code(_ kind: DisplayKind) -> String {
        switch kind {
        case .dm: "DM"
        case .channel: "CH"
        case .thread: "TH"
        }
    }

    static func kindName(_ kind: DisplayKind) -> String {
        switch kind {
        case .dm: "Direct message"
        case .channel: "Mention in channel"
        case .thread: "Mention in thread"
        }
    }

    static func firstName(_ name: String) -> String {
        name.split(separator: " ").first.map(String.init) ?? name
    }

    /// The person, or a group DM's members by first name.
    static func name(_ row: DisplayRow) -> String {
        let members = row.last.participants
        if row.isGroup, !members.isEmpty { return members.map(firstName).joined(separator: ", ") }
        return row.last.authorName
    }

    static func channel(_ item: Item) -> String {
        let name = item.channelName ?? "channel"
        return name.hasPrefix("#") ? name : "#" + name
    }

    /// Initials for the photo fallback.
    static func initials(_ name: String) -> String {
        String(name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first))
    }

    /// Waiting time: `now`, `14m`, `1h 12m`, `1d 0h`.
    static func age(_ date: Date, now: Date) -> String {
        let m = max(0, Int(now.timeIntervalSince(date) / 60))
        if m < 1 { return "now" }
        if m < 60 { return "\(m)m" }
        if m < 1440 { return "\(m / 60)h " + String(format: "%02dm", m % 60) }
        return "\(m / 1440)d \((m % 1440) / 60)h"
    }

    /// `14:32:05` for the status strip.
    static func seconds(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}

/// Opening a row in Slack: the desktop app on the message when it is installed and the team id
/// is known (`SlackDesktop`, docs/Slack desktop app.md), else the https permalink.
enum SlackLink {
    @MainActor @discardableResult
    static func open(_ item: Item, teamId: String?) -> Bool {
        let installed = URL(string: "slack://open").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } != nil
        guard let url = SlackDesktop.url(for: item, teamId: teamId, slackAppInstalled: installed) else { return false }
        return NSWorkspace.shared.open(url)
    }
}
