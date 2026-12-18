import AppKit
import ArgoCore
import SwiftUI

/// Colours, type and geometry of the window's one dark theme: the green of Slack's sidebar,
/// Slack's cyan badge, and three type colours tuned to read on the green.
enum Theme {
    static let panel = Color(hex: 0x2E654F)
    static let panel2 = Color(hex: 0x285A46)
    static let rule = Color(hex: 0x3E735E)
    static let ruleStrong = Color(hex: 0x568B78)
    /// A lit button's fill: the strong rule's colour.
    static let tile = ruleStrong
    static let ink = Color.white
    static let ink2 = Color(hex: 0xE1EDE7)
    static let ink3 = Color(hex: 0xCFE1D8)
    static let hover = Color(hex: 0x346B55)
    static let typeDM = Color(hex: 0x6CC4F0)
    static let typeCH = Color(hex: 0xF0E442)
    static let typeTH = Color(hex: 0xF29A2E)
    static let chipInk = Color(hex: 0x0F2A20)
    static let badge = Color(hex: 0x8FD5DB)
    static let badgeInk = Color(hex: 0x15353F)
    static let ok = Color(hex: 0x5BE38F)
    static let bad = Color(hex: 0xFF6B60)
    /// `bad` mixed 13% into `panel` (sRGB), precomputed: the banner's fill.
    static let bannerBad = Color(hex: 0x496651)
    /// `bad` mixed 35% into `panel` (sRGB), precomputed: the setup alert's edge.
    static let alertEdge = Color(hex: 0x776755)
    static let shadowColor = Color(hex: 0x04140E)
    static let edge = Color(hex: 0x041810).opacity(0.55)
    /// The empty note's dots: `shadowColor` mixed 20% into `panel2` (sRGB), precomputed, at the
    /// dot's top, fading to `panel2`; a faint white edge shows below each dot.
    static let emptyDotTop = Color(hex: 0x214C3B)
    static let emptyDotEdge = ink.opacity(0.06)

    // Geometry. The tips card draws its leader lines from these too.

    static let width: CGFloat = 372
    static let radius: CGFloat = 10
    /// The header and the folded bar; the panel keeps at least this much on screen.
    static let headerHeight: CGFloat = 40
    static let headerLeading: CGFloat = 14
    static let headerTrailing: CGFloat = 12
    /// The Sightline mark, and the header's fold dash beside it.
    static let markSize: CGFloat = 18
    /// A row's message part, on the row's 4 pt grid: the trailing inset ends the text 12 pt
    /// before the Mark addressed cell's line.
    static let rowInsets = EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 12)
    /// The row's lines: name line, the gap below it, details line (the chip's height too).
    static let nameLine: CGFloat = 16
    static let lineGap: CGFloat = 4
    static let detailsLine: CGFloat = 16
    /// The gap above the preview and above the snippet.
    static let previewGap: CGFloat = 8
    static let previewFontSize: CGFloat = 12.5
    /// The preview's line pitch, and the leading that gives it: SwiftUI spaces lines by the
    /// font's own height, so the rest of the pitch goes between the lines and, split in two,
    /// above and below the text.
    static let previewLine: CGFloat = 18
    static let previewLeading: CGFloat = {
        let f = NSFont.systemFont(ofSize: previewFontSize)
        return max(0, previewLine - (f.ascender - f.descender + f.leading))
    }()
    /// The Mark addressed cell at the row's right edge, behind its 1 pt line.
    static let cellWidth: CGFloat = 40
    /// The padding around the tips card's content.
    static let cardPadding: CGFloat = 14
    /// A status strip cell; its text sits 1 pt low.
    static let stripCellInsets = EdgeInsets(top: 7, leading: 12, bottom: 6, trailing: 12)
    /// A row counts as in view once it reaches this far past the list's edge.
    static let seenMargin: CGFloat = 12
    /// The empty note's dots, and the gap between them.
    static let emptyDot: CGFloat = 4

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func color(_ kind: DisplayKind) -> Color {
        switch kind {
        case .dm: typeDM
        case .channel: typeCH
        case .thread: typeTH
        }
    }
}

/// The Command Line Tools ship no SwiftUI macro plugin, so the `@State` macro of the
/// newer SDKs cannot expand here. A typealias reaches the underlying property wrapper
/// (docs/Command Line Tools toolchain.md "No `@State`").
typealias ViewState<Value> = SwiftUI.State<Value>

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// True while views are rendered to PNG by `--render-png`; swaps platform views for plain ones.
private struct OffscreenKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var offscreen: Bool {
        get { self[OffscreenKey.self] }
        set { self[OffscreenKey.self] = newValue }
    }
}

/// Outlined button on the green (Sign in, setup).
struct OutlineButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        @ViewState private var hovering = false

        var body: some View {
            let lit = hovering || configuration.isPressed
            configuration.label
                .font(Theme.ui(12, .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(lit ? Theme.tile : Theme.panel))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(lit ? Theme.tile : Theme.ruleStrong, lineWidth: 1))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// Slack's round cyan badge with a dark number.
struct CountBadge: View {
    let count: Int
    var size: CGFloat = 11.5
    var height: CGFloat = 18

    var body: some View {
        Text("\(count)")
            .font(Theme.ui(size, .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.badgeInk)
            .padding(.horizontal, 5)
            .frame(minWidth: height, minHeight: height)
            .background(Capsule().fill(Theme.badge))
    }
}

/// The status lamp: a 7 pt square with a soft ring.
struct Lamp: View {
    let ok: Bool
    var ring = true

    var body: some View {
        let c = ok ? Theme.ok : Theme.bad
        RoundedRectangle(cornerRadius: 1, style: .continuous)
            .fill(c)
            .frame(width: 7, height: 7)
            .background {
                if ring { RoundedRectangle(cornerRadius: 2).fill(c.opacity(ok ? 0.25 : 0.3)).padding(-2) }
            }
    }
}
