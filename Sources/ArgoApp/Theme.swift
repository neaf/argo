import AppKit
import ArgoCore
import SwiftUI

/// Colours and type from prototype/cockpit.html (:root variables): the user's Slack sidebar green,
/// Slack's cyan badge, and three type colours tuned to read on the green. One theme only.
enum Theme {
    static let panel = Color(hex: 0x2E654F)
    static let panel2 = Color(hex: 0x285A46)
    static let rule = Color(hex: 0x3E735E)
    static let ruleStrong = Color(hex: 0x568B78)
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
    /// `color-mix(in srgb, --bad 13%, --panel)`.
    static let bannerBad = Color(hex: 0x496651)
    /// `color-mix(in srgb, --bad 35%, --panel)`: the setup alert's edge.
    static let alertEdge = Color(hex: 0x776755)
    static let shadowColor = Color(hex: 0x04140E)
    static let edge = Color(hex: 0x041810).opacity(0.55)

    static let width: CGFloat = 372
    static let radius: CGFloat = 10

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
/// newer SDKs cannot expand here. A typealias reaches the underlying property wrapper.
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

/// `.btn`: outlined button on the green (Sign in, Undo).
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

/// `.icon-btn`: borderless 24 pt button that lights up with the Slack tile colour.
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        @ViewState private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? Theme.ink : Theme.ink2)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(hovering || configuration.isPressed ? Theme.tile : .clear))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// `.act`: the 26 pt outlined row actions. `done` inverts to white on hover.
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
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(fill))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(border, lineWidth: 1))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// Slack's round cyan badge with a dark number (`.badge`).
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

/// The status lamp: a 7 pt square with a soft ring (`.lamp`).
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
