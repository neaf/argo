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
    /// A lit button's fill (the same value as `ruleStrong`).
    static let tile = Color(hex: 0x568B78)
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

    // Geometry. The tips card draws its leader lines from these too.

    static let width: CGFloat = 372
    static let radius: CGFloat = 10
    /// The header and the folded bar; the panel keeps at least this much on screen.
    static let headerHeight: CGFloat = 40
    static let headerLeading: CGFloat = 14
    static let headerTrailing: CGFloat = 12
    /// The Sightline mark, and the header's fold dash beside it.
    static let markSize: CGFloat = 18
    static let rowInsets = EdgeInsets(top: 12, leading: 14, bottom: 13, trailing: 10)
    /// A row's two action buttons: side and the gap between them.
    static let actionSize: CGFloat = 26
    static let actionGap: CGFloat = 4
    /// The padding around the tips card's content.
    static let cardPadding: CGFloat = 14
    /// A status strip cell; its text sits 1 pt low.
    static let stripCellInsets = EdgeInsets(top: 7, leading: 12, bottom: 6, trailing: 12)
    /// A row counts as in view once it reaches this far past the list's edge.
    static let seenMargin: CGFloat = 12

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


/// A row's outlined action buttons. `done` inverts to white on hover.
struct RowActionStyle: ButtonStyle {
    var done = false

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, done: done)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        let done: Bool
        @ViewState private var hovering = false

        var body: some View {
            let lit = hovering || configuration.isPressed
            let fill: Color = lit ? (done ? Theme.ink : Theme.tile) : .clear
            let border: Color = lit ? (done ? Theme.ink : Theme.tile) : Theme.ruleStrong
            let ink: Color = lit ? (done ? Theme.panel : Theme.ink) : (done ? Theme.ink : Theme.ink2)
            configuration.label
                .foregroundStyle(ink)
                .frame(width: Theme.actionSize, height: Theme.actionSize)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(fill))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(border, lineWidth: 1))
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
