import AppKit
import SwiftUI

/// Colours and type from prototype/index.html (:root variables).
enum Theme {
    static let ink = Color(hex: 0x1C2A31)
    static let muted = Color(hex: 0x5C6B71)
    static let faint = Color(hex: 0x8C999E)
    static let body = Color(hex: 0x2E3D44)
    static let surface = Color(hex: 0xF3F6F5)
    static let line = Color(hex: 0x1C2A31).opacity(0.10)
    static let peacock = Color(hex: 0x1D6A72)
    static let peacockDeep = Color(hex: 0x17575E)
    static let peacockSoft = Color(hex: 0x1D6A72).opacity(0.10)
    static let gold = Color(hex: 0xB98F2F)
    static let goldSoft = Color(hex: 0xB98F2F).opacity(0.14)
    static let hoverFill = Color(hex: 0x1C2A31).opacity(0.07)

    static let width: CGFloat = 336

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
    static func mono(_ size: CGFloat) -> Font {
        .system(size: size, design: .monospaced)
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

/// Frosted glass behind the window, tinted with the prototype's surface colour.
struct Frost<S: InsettableShape>: View {
    let shape: S
    let tint: Double
    @Environment(\.offscreen) private var offscreen

    var body: some View {
        ZStack {
            if !offscreen { VisualEffect().clipShape(shape) }
            shape.fill(Theme.surface.opacity(offscreen ? max(tint, 0.94) : tint))
        }
    }
}

private struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Small borderless button with the prototype's hover fill (`.icon-btn`, `.act`).
struct HoverButtonStyle: ButtonStyle {
    var radius: CGFloat = 7
    var hoverFill: Color = Theme.hoverFill

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, radius: radius, hoverFill: hoverFill)
    }

    private struct HoverBody: View {
        let configuration: Configuration
        let radius: CGFloat
        let hoverFill: Color
        @ViewState private var hovering = false

        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(hovering || configuration.isPressed ? hoverFill : .clear))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// Filled peacock button (`.toast .undo`).
struct FilledButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FilledBody(configuration: configuration)
    }

    private struct FilledBody: View {
        let configuration: Configuration
        @ViewState private var hovering = false

        var body: some View {
            configuration.label
                .font(Theme.ui(12, .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering || configuration.isPressed ? Theme.peacockDeep : Theme.peacock))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
