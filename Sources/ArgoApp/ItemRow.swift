import AppKit
import ArgoCore
import SwiftUI

/// One row: a DM conversation or a mention (prototype `.row`). Grid: photo | text | actions.
struct ItemRow: View {
    let row: DisplayRow
    let model: AppModel
    let isLast: Bool
    let onOpen: () -> Void
    let onDone: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false
    @ViewState private var washOn: Bool
    @ViewState private var tagOn: Bool
    private let parsed: SlackText.Parsed

    init(row: DisplayRow, model: AppModel, fresh: AppModel.Fresh?, isLast: Bool,
         onOpen: @escaping () -> Void, onDone: @escaping () -> Void) {
        self.row = row
        self.model = model
        self.isLast = isLast
        self.onOpen = onOpen
        self.onDone = onDone
        self.parsed = SlackText.parse(row.last.text)
        _washOn = State(initialValue: fresh != nil)
        _tagOn = State(initialValue: fresh != nil)
    }

    var body: some View {
        let name = RowLabels.name(row)
        let stale = !model.statusOK
        HStack(alignment: .top, spacing: 9) {
            RowAvatar(row: row, model: model, hovering: hovering)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    HStack(spacing: 7) {
                        Text(name)
                            .font(Theme.ui(13, .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if tagOn { NewTag().transition(.opacity) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(RowLabels.clock(row.last.date, now: model.now))
                        .font(Theme.mono(11.5))
                        .monospacedDigit()
                        .fixedSize()
                }
                .frame(height: 17)
                HStack(alignment: .center, spacing: 6) {
                    Chip(kind: row.kind)
                    whereText
                        .font(Theme.ui(11.5))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                    if row.count > 1 {
                        Text("\(row.count) msgs")
                            .font(Theme.mono(10.5))
                            .monospacedDigit()
                            .foregroundStyle(Theme.ink3)
                            .fixedSize()
                            .padding(.leading, 3)
                            .help("Messages waiting")
                    }
                    Spacer(minLength: 0)
                    Text(RowLabels.age(row.oldest, now: model.now))
                        .font(Theme.mono(11))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink3)
                        .fixedSize()
                        .help("Waiting")
                }
                .frame(height: 15)
                .padding(.top, 2)
                if !parsed.preview.characters.isEmpty || row.isGroup {
                    preview
                        .font(Theme.ui(12.5))
                        .lineSpacing(1.8)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 5)
                }
                if let code = parsed.code {
                    Snippet(code: code)
                        .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 4) {
                Button(action: onDone) {
                    Glyph.check
                        .stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                        .frame(width: 13, height: 13)
                }
                .buttonStyle(RowActionStyle(done: true))
                .help("Mark addressed")
                .accessibilityLabel("Mark addressed: \(name)")
                Button(action: onOpen) {
                    Glyph.open
                        .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 11, height: 11)
                }
                .buttonStyle(RowActionStyle())
                .help("Open in Slack")
                .accessibilityLabel("Open in Slack")
            }
        }
        .padding(EdgeInsets(top: 9, leading: 12, bottom: 10, trailing: 8))
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(stale ? 0.62 : 1)
        .background {
            ZStack {
                Theme.hover.opacity(hovering ? 1 : 0)
                Theme.ink.opacity(washOn ? 0.09 : 0)
            }
        }
        .overlay(alignment: .bottom) {
            if !isLast { Rule() }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onAppear(perform: settle)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(name))
        .accessibilityAction(named: "Open in Slack", onOpen)
        .accessibilityAction(named: "Mark addressed", onDone)
    }

    private var whereText: Text {
        let item = row.last
        switch row.kind {
        case .dm:
            return Text(row.isGroup ? "Group DM with you" : "Direct message to you")
        case .channel:
            return Text(RowLabels.channel(item)).font(Theme.mono(11)).foregroundStyle(Theme.ink)
        case .thread:
            return Text(RowLabels.channel(item)).font(Theme.mono(11)).foregroundStyle(Theme.ink)
                + Text(" › thread")
        }
    }

    private var preview: Text {
        let body = Text(parsed.preview)
        guard row.isGroup else { return body }
        return Text("\(RowLabels.firstName(row.last.authorName)): ").fontWeight(.semibold) + body
    }

    private func accessibilityText(_ name: String) -> String {
        let msgs = row.count > 1 ? ", \(row.count) messages" : ""
        return "\(RowLabels.kindName(row.kind)) from \(name)\(msgs), waiting \(RowLabels.age(row.oldest, now: model.now))"
    }

    /// Arrival: the wash holds, then fades by ~5 s; the "New" tag fades out at the end.
    private func settle() {
        guard washOn || tagOn else { return }
        if reduceMotion {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { washOn = false; tagOn = false }
            return
        }
        withAnimation(.easeInOut(duration: 2.5).delay(2.5)) { washOn = false }
        withAnimation(.easeOut(duration: 1).delay(4)) { tagOn = false }
    }
}

/// Type code chip: colour plus a two-letter code, so the key survives without colour vision.
struct Chip: View {
    let kind: DisplayKind

    var body: some View {
        Text(RowLabels.code(kind))
            .font(Theme.mono(9.5, .heavy))
            .kerning(0.3)
            .foregroundStyle(Theme.chipInk)
            .padding(.horizontal, 3)
            .frame(minWidth: 22, minHeight: 15)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.color(kind)))
            .fixedSize()
            .help(RowLabels.kindName(kind))
    }
}

private struct NewTag: View {
    var body: some View {
        Text("New")
            .font(Theme.ui(10, .bold))
            .foregroundStyle(Theme.badgeInk)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(Theme.badge))
            .fixedSize()
    }
}

/// Code from the message, kept readable: monospaced, no wrapping, two lines.
struct Snippet: View {
    let code: String

    var body: some View {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false).prefix(2).map(String.init)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line)
                    .font(Theme.mono(11))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(height: 16.5, alignment: .leading)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 7)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.panel2))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.rule, lineWidth: 1))
    }
}

// MARK: Photos

/// The row's photo: one 34 pt face, or for a group DM two faces stacked on the diagonal, the
/// latest sender in front, ringed in the row colour.
private struct RowAvatar: View {
    let row: DisplayRow
    let model: AppModel
    let hovering: Bool

    var body: some View {
        let last = row.last
        if row.isGroup {
            let back = backMember
            ZStack(alignment: .topLeading) {
                Face(userId: back.id, name: back.name, size: 23, radius: 5, font: 9, model: model)
                Face(userId: last.authorId, name: last.authorName, size: 23, radius: 5, font: 9, model: model)
                    .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(hovering ? Theme.hover : Theme.panel).padding(-2))
                    .offset(x: 11, y: 11)
            }
            .frame(width: 34, height: 34, alignment: .topLeading)
        } else {
            Face(userId: last.authorId, name: last.authorName, size: 34, radius: 6, font: 12.5, model: model)
        }
    }

    /// Another member of the group for the back photo.
    private var backMember: (id: String, name: String) {
        let last = row.last
        let names = last.participants, ids = last.participantIds
        for (i, name) in names.enumerated() where name != last.authorName {
            return (ids.indices.contains(i) ? ids[i] : "", name)
        }
        return ("", names.first ?? last.authorName)
    }
}

/// One face: the cached photo, a drawn sample portrait (fake mode), or initials.
private struct Face: View {
    let userId: String
    let name: String
    let size: CGFloat
    let radius: CGFloat
    let font: CGFloat
    let model: AppModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(Theme.rule)
            if let image = PhotoCache.image(model.avatarFile(userId), token: model.avatarToken) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
            } else if model.samplePortrait(userId) {
                Portrait(name: name)
            } else {
                Text(RowLabels.initials(name))
                    .font(Theme.ui(font, .bold))
                    .kerning(0.1)
                    .foregroundStyle(Theme.ink)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

/// Decoded photos, by file path and modification date (a refreshed photo replaces the file).
/// The file is looked at again only when `token` (the model's avatar token) changes, so drawing
/// the list, as when the window unfolds, touches no files.
@MainActor enum PhotoCache {
    private struct Entry {
        let token: Int
        let modified: Date?
        let image: NSImage
    }

    private static var images: [String: Entry] = [:]

    static func image(_ url: URL?, token: Int) -> NSImage? {
        guard let url else { return nil }
        let cached = images[url.path]
        if let cached, cached.token == token { return cached.image }
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let cached, cached.modified == modified {
            images[url.path] = Entry(token: token, modified: modified, image: cached.image)
            return cached.image
        }
        guard let image = NSImage(contentsOf: url) else { return nil }
        images[url.path] = Entry(token: token, modified: modified, image: image)
        return image
    }
}

/// The prototype's drawn stand-in photo (48 × 48 view box), picked from a hash of the name.
struct Portrait: View {
    let name: String

    private static let skin: [UInt32] = [0xF1C9A5, 0xE0AC80, 0xC68B5E, 0x9C6640, 0x6E452B, 0xF5D6C0]
    private static let hair: [UInt32] = [0x1E1714, 0x3B2A1E, 0x6A4A2C, 0xA87A44, 0x2A2A2E, 0x8C3B22]
    private static let bg: [UInt32] = [0x6C8A9A, 0x8A7D6B, 0x5E7C6A, 0x7D6C8C, 0x9A7462, 0x5F7390, 0x86906A]
    private static let shirt: [UInt32] = [0x2F4858, 0xD9D4CB, 0x7A3E3E, 0x3E5C45, 0x4B4F7A, 0xC9A24B, 0x2B2B2B]

    /// FNV-1a over UTF-16 units, as the prototype's `hash()`.
    static func hash(_ s: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for u in s.utf16 { h = (h ^ UInt32(u)) &* 16_777_619 }
        return h
    }

    var body: some View {
        let h = Self.hash(name)
        func pick(_ a: [UInt32], _ k: UInt32) -> Color { Color(hex: a[Int((h >> k) % UInt32(a.count))]) }
        let skin = pick(Self.skin, 0), hair = pick(Self.hair, 3), bg = pick(Self.bg, 7), shirt = pick(Self.shirt, 11)
        let style = Int((h >> 15) % 4)
        return Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 48, y: size.height / 48)
            ctx.fill(Path(CGRect(x: 0, y: 0, width: 48, height: 48)), with: .color(bg))
            var body = Path()
            body.move(to: pt(6, 48))
            body.addCurve(to: pt(24, 34.5), control1: pt(7.5, 39), control2: pt(14.5, 34.5))
            body.addCurve(to: pt(42, 48), control1: pt(33.5, 34.5), control2: pt(40.5, 39))
            body.closeSubpath()
            ctx.fill(body, with: .color(shirt))
            ctx.fill(Path(roundedRect: CGRect(x: 20.5, y: 27, width: 7, height: 9), cornerRadius: 3), with: .color(skin))
            ctx.fill(Path(ellipseIn: CGRect(x: 24 - 8.6, y: 21 - 10, width: 17.2, height: 20)), with: .color(skin))
            ctx.fill(Self.hairPath(style), with: .color(hair))
            ctx.fill(Path(CGRect(x: 0, y: 0, width: 48, height: 48)),
                     with: .radialGradient(Gradient(colors: [.white.opacity(0.22), .white.opacity(0)]),
                                           center: pt(16.8, 14.4), startRadius: 0, endRadius: 38.4))
        }
    }

    private static func circle(_ p: inout Path, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
        p.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }

    static func hairPath(_ style: Int) -> Path {
        var p = Path()
        switch style {
        case 0:
            p.move(to: pt(14, 21))
            p.addCurve(to: pt(24, 10), control1: pt(14, 14), control2: pt(18.5, 10))
            p.addCurve(to: pt(34, 21), control1: pt(29.5, 10), control2: pt(34, 14))
            p.addCurve(to: pt(24, 16.5), control1: pt(32, 18), control2: pt(29, 16.5))
            p.addCurve(to: pt(14, 21), control1: pt(19, 16.5), control2: pt(16, 18))
            p.closeSubpath()
        case 1:
            p.move(to: pt(12.5, 30))
            p.addCurve(to: pt(24, 11), control1: pt(11.5, 18), control2: pt(15.5, 11))
            p.addCurve(to: pt(35.5, 30), control1: pt(32.5, 11), control2: pt(36.5, 18))
            p.addCurve(to: pt(32.5, 20), control1: pt(34, 26), control2: pt(33.5, 22))
            p.addCurve(to: pt(15.5, 20), control1: pt(29.5, 21), control2: pt(21.5, 21))
            p.addCurve(to: pt(12.5, 30), control1: pt(14.5, 22), control2: pt(14, 26))
            p.closeSubpath()
        case 2:
            circle(&p, 24, 9.5, 4.5)
            p.move(to: pt(14.5, 20))
            p.addCurve(to: pt(24, 10.5), control1: pt(14.5, 14), control2: pt(18.5, 10.5))
            p.addCurve(to: pt(33.5, 20), control1: pt(29.5, 10.5), control2: pt(33.5, 14))
            p.addCurve(to: pt(24, 16.5), control1: pt(30.5, 17.5), control2: pt(27.5, 16.5))
            p.addCurve(to: pt(14.5, 20), control1: pt(20.5, 16.5), control2: pt(17.5, 17.5))
            p.closeSubpath()
        default:
            for (x, y, r) in [(17, 15, 4), (22, 12, 4.5), (27.5, 12.5, 4.5), (31.5, 16, 3.8), (15.5, 19.5, 3), (33, 20, 3)]
                as [(CGFloat, CGFloat, CGFloat)] {
                circle(&p, x, y, r)
            }
        }
        return p
    }
}
