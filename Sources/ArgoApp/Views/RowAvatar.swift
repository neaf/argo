import AppKit
import ArgoCore
import SwiftUI

/// The row's photo: one 36 pt face, as tall as the name and details lines together, or for a
/// group DM two 24 pt faces stacked on the diagonal, the latest sender in front, ringed in
/// `ring` (the message part's fill).
struct RowAvatar: View {
    let row: DisplayRow
    let model: AppModel
    let ring: Color

    var body: some View {
        let last = row.last
        if row.isGroup {
            let back = backMember
            ZStack(alignment: .topLeading) {
                Face(userId: back.id, name: back.name, size: 24, radius: 5, font: 9, model: model)
                Face(userId: last.authorId, name: last.authorName, size: 24, radius: 5, font: 9, model: model)
                    .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(ring).padding(-2))
                    .offset(x: 12, y: 12)
            }
            .frame(width: 36, height: 36, alignment: .topLeading)
        } else {
            Face(userId: last.authorId, name: last.authorName, size: 36, radius: 6, font: 12.5, model: model)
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
            switch model.photo(userId) {
            case .file(let url):
                if let image = PhotoCache.image(url, token: model.avatarToken) {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                } else {
                    initials
                }
            case .sample:
                Portrait(name: name)
            case .none:
                initials
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
    }

    private var initials: some View {
        Text(RowLabels.initials(name))
            .font(Theme.ui(font, .bold))
            .kerning(0.1)
            .foregroundStyle(Theme.ink)
    }
}

/// Decoded photos, by file path and modification date (a refreshed photo replaces the file).
/// The file is looked at again only when `token` (the model's avatar token) changes, so drawing
/// the list, as when the window unfolds, touches no files. Past `limit` entries, a new token
/// drops the photos no row drew under the token before it.
@MainActor enum PhotoCache {
    private struct Entry {
        let token: Int
        let modified: Date?
        let image: NSImage
    }

    /// About one photo per conversation of a full list (about 200), and their group members.
    static let limit = 400
    private static var images: [String: Entry] = [:]
    private static var latestToken = Int.min

    static func image(_ url: URL?, token: Int) -> NSImage? {
        guard let url else { return nil }
        if token > latestToken {
            if images.count > limit { images = images.filter { $0.value.token >= latestToken } }
            latestToken = token
        }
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

/// A drawn stand-in photo (48 × 48 view box), picked from a hash of the name.
struct Portrait: View {
    let name: String

    private static let skin: [UInt32] = [0xF1C9A5, 0xE0AC80, 0xC68B5E, 0x9C6640, 0x6E452B, 0xF5D6C0]
    private static let hair: [UInt32] = [0x1E1714, 0x3B2A1E, 0x6A4A2C, 0xA87A44, 0x2A2A2E, 0x8C3B22]
    private static let bg: [UInt32] = [0x6C8A9A, 0x8A7D6B, 0x5E7C6A, 0x7D6C8C, 0x9A7462, 0x5F7390, 0x86906A]
    private static let shirt: [UInt32] = [0x2F4858, 0xD9D4CB, 0x7A3E3E, 0x3E5C45, 0x4B4F7A, 0xC9A24B, 0x2B2B2B]

    /// FNV-1a over the name's Unicode scalars, so a name with an emoji or another character
    /// beyond the Basic Multilingual Plane hashes one value per character, not per UTF-16 half.
    static func hash(_ s: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for u in s.unicodeScalars { h = (h ^ u.value) &* 16_777_619 }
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
