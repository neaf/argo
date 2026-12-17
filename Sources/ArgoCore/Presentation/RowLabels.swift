import Foundation

/// Labels for a row: its type, who, where it was said, and when.
public enum RowLabels {
    public static func code(_ kind: DisplayKind) -> String {
        switch kind {
        case .dm: "DM"
        case .channel: "CH"
        case .thread: "TH"
        }
    }

    public static func kindName(_ kind: DisplayKind) -> String {
        switch kind {
        case .dm: "Direct message"
        case .channel: "Mention in channel"
        case .thread: "Mention in thread"
        }
    }

    public static func firstName(_ name: String) -> String {
        name.split(separator: " ").first.map(String.init) ?? name
    }

    /// The person, or a group DM's members by first name.
    public static func name(_ row: DisplayRow) -> String {
        let members = row.last.participants
        if row.isGroup, !members.isEmpty { return members.map(firstName).joined(separator: ", ") }
        return row.last.authorName
    }

    /// A group DM's preview starts with the sender's first name, "Ines: ". Nothing for an empty
    /// preview (an image-only message), so the name never stands alone.
    public static func previewPrefix(_ row: DisplayRow, preview: MessagePreview) -> String? {
        guard row.isGroup, !preview.isEmpty else { return nil }
        return firstName(row.last.authorName) + ": "
    }

    public static func channel(_ item: Item) -> String {
        let name = item.channelName ?? "channel"
        return name.hasPrefix("#") ? name : "#" + name
    }

    /// Initials for the photo fallback.
    public static func initials(_ name: String) -> String {
        String(name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first))
    }

    /// Waiting time: `now`, `14m`, `1h 12m`, `1d 0h`.
    public static func age(_ date: Date, now: Date) -> String {
        let m = max(0, Int(now.timeIntervalSince(date) / 60))
        if m < 1 { return "now" }
        if m < 60 { return "\(m)m" }
        if m < 1440 { return "\(m / 60)h " + String(format: "%02dm", m % 60) }
        return "\(m / 1440)d \((m % 1440) / 60)h"
    }

    /// `14:32:05` for the status strip.
    public static func seconds(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// What VoiceOver reads for the whole row.
    public static func accessibility(_ row: DisplayRow, now: Date) -> String {
        let msgs = row.count > 1 ? ", \(row.count) messages" : ""
        return "\(kindName(row.kind)) from \(name(row))\(msgs), waiting \(age(row.oldest, now: now))"
    }
}
