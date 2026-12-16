import AppKit
import ArgoCore
import SwiftUI

/// A path drawn in SVG view-box units, scaled to fit its frame.
struct VectorIcon: Shape {
    let viewBox: CGSize
    let draw: @Sendable (inout Path) -> Void

    func path(in rect: CGRect) -> Path {
        var p = Path()
        draw(&p)
        let s = min(rect.width / viewBox.width, rect.height / viewBox.height)
        let dx = rect.minX + (rect.width - viewBox.width * s) / 2
        let dy = rect.minY + (rect.height - viewBox.height * s) / 2
        return p.applying(CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: dx, ty: dy))
    }
}

private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

/// The prototype's inline SVG glyphs, path for path.
enum Glyph {
    static let dm = VectorIcon(viewBox: CGSize(width: 16, height: 16)) { p in
        p.move(to: pt(2.5, 3.5))
        p.addLine(to: pt(13.5, 3.5)); p.addLine(to: pt(13.5, 10.5)); p.addLine(to: pt(7.5, 10.5))
        p.addLine(to: pt(4, 13)); p.addLine(to: pt(4, 10.5)); p.addLine(to: pt(2.5, 10.5))
        p.closeSubpath()
    }

    static let group = VectorIcon(viewBox: CGSize(width: 18, height: 16)) { p in
        p.addEllipse(in: CGRect(x: 6.5 - 2.6, y: 6 - 2.6, width: 5.2, height: 5.2))
        p.addEllipse(in: CGRect(x: 12 - 2.6, y: 6 - 2.6, width: 5.2, height: 5.2))
        p.move(to: pt(1.8, 13.5))
        p.addCurve(to: pt(6.5, 10.1), control1: pt(2.4, 11.3), control2: pt(4.2, 10.1))
        p.addCurve(to: pt(11.2, 13.5), control1: pt(8.8, 10.1), control2: pt(10.6, 11.3))
        p.move(to: pt(9.6, 10.4))
        p.addCurve(to: pt(12, 10.1), control1: pt(10.3, 10.2), control2: pt(11.1, 10.1))
        p.addCurve(to: pt(16.7, 13.5), control1: pt(14.3, 10.1), control2: pt(16.1, 11.3))
    }

    static let channel = VectorIcon(viewBox: CGSize(width: 16, height: 16)) { p in
        p.addEllipse(in: CGRect(x: 8 - 2.6, y: 8 - 2.6, width: 5.2, height: 5.2))
        p.move(to: pt(10.6, 8))
        p.addLine(to: pt(10.6, 9.2))
        p.addCurve(to: pt(12.6, 10.6), control1: pt(10.6, 10.4), control2: pt(11.6, 11.1))
        p.addCurve(to: pt(14, 8), control1: pt(13.6, 10.1), control2: pt(14, 9))
        // SVG "A6 6 0 1 0 10.4 13.5": the long way round, counter-clockwise on screen.
        p.addArc(center: pt(8, 8), radius: 6, startAngle: .degrees(0),
                 endAngle: .radians(atan2(5.5, 2.4)), clockwise: true)
    }

    static let thread = VectorIcon(viewBox: CGSize(width: 16, height: 16)) { p in
        p.move(to: pt(3, 3))
        p.addLine(to: pt(3, 7.5))
        p.addCurve(to: pt(6.5, 11), control1: pt(3, 9.5), control2: pt(4.5, 11))
        p.addLine(to: pt(13, 11))
        p.move(to: pt(10, 8)); p.addLine(to: pt(13, 11)); p.addLine(to: pt(10, 14))
    }

    static let check = VectorIcon(viewBox: CGSize(width: 12, height: 12)) { p in
        p.move(to: pt(2.5, 6.3)); p.addLine(to: pt(4.8, 8.5)); p.addLine(to: pt(9.5, 3.5))
    }

    static let open = VectorIcon(viewBox: CGSize(width: 12, height: 12)) { p in
        p.move(to: pt(5, 2.5)); p.addLine(to: pt(2.5, 2.5)); p.addLine(to: pt(2.5, 9.5))
        p.addLine(to: pt(9.5, 9.5)); p.addLine(to: pt(9.5, 7))
        p.move(to: pt(7, 2.5)); p.addLine(to: pt(9.5, 2.5)); p.addLine(to: pt(9.5, 5))
        p.move(to: pt(9.5, 2.5)); p.addLine(to: pt(5.5, 6.5))
    }

    static let collapse = VectorIcon(viewBox: CGSize(width: 14, height: 14)) { p in
        p.move(to: pt(3, 7)); p.addLine(to: pt(11, 7))
    }

    /// Order toggle: a short and a long bar with an arrow, in the same stroke language.
    static let order = VectorIcon(viewBox: CGSize(width: 14, height: 14)) { p in
        p.move(to: pt(4, 2.5)); p.addLine(to: pt(4, 11.5))
        p.move(to: pt(1.8, 9.3)); p.addLine(to: pt(4, 11.5)); p.addLine(to: pt(6.2, 9.3))
        p.move(to: pt(8, 3.5)); p.addLine(to: pt(12.5, 3.5))
        p.move(to: pt(8, 7)); p.addLine(to: pt(11, 7))
        p.move(to: pt(8, 10.5)); p.addLine(to: pt(9.5, 10.5))
    }

    static func kind(_ kind: ItemKind) -> VectorIcon {
        switch kind {
        case .dm: dm
        case .groupDM: group
        case .channelMention: channel
        case .threadMention: thread
        }
    }
}

/// Sightline mark geometry (view box 16×16).
enum SightlineGeometry {
    static let corners = VectorIcon(viewBox: CGSize(width: 16, height: 16)) { p in
        p.move(to: pt(2, 5.4)); p.addLine(to: pt(2, 2)); p.addLine(to: pt(5.4, 2))
        p.move(to: pt(10.6, 2)); p.addLine(to: pt(14, 2)); p.addLine(to: pt(14, 5.4))
        p.move(to: pt(14, 10.6)); p.addLine(to: pt(14, 14)); p.addLine(to: pt(10.6, 14))
        p.move(to: pt(5.4, 14)); p.addLine(to: pt(2, 14)); p.addLine(to: pt(2, 10.6))
    }
    static let diamond = VectorIcon(viewBox: CGSize(width: 16, height: 16)) { p in
        p.move(to: pt(8, 4.6)); p.addLine(to: pt(11.4, 8)); p.addLine(to: pt(8, 11.4))
        p.addLine(to: pt(4.6, 8)); p.closeSubpath()
    }
}

/// Four viewfinder corners; a gold diamond inside while something waits.
/// Bumping `sightToken` plays the arrival: the frame closes in once, the diamond fades in.
struct Sightline: View {
    let on: Bool
    var size: CGFloat = 20
    var sightToken: Int = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var frameScale: CGFloat = 1
    @ViewState private var frameOpacity: Double = 1
    @ViewState private var diamondScale: CGFloat = 1
    @ViewState private var diamondOpacity: Double = 1

    var body: some View {
        let unit = size / 16
        ZStack {
            SightlineGeometry.corners
                .stroke(Theme.peacock, style: StrokeStyle(lineWidth: (on ? 1.6 : 1.2) * unit, lineCap: .square))
                .scaleEffect(frameScale)
                .opacity(frameOpacity)
            if on {
                SightlineGeometry.diamond
                    .fill(Theme.gold)
                    .scaleEffect(diamondScale)
                    .opacity(diamondOpacity)
            }
        }
        .frame(width: size, height: size)
        .onChange(of: sightToken) { play() }
        .accessibilityHidden(true)
    }

    private func play() {
        guard !reduceMotion else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            frameScale = 1.18; frameOpacity = 0.5
            diamondScale = 0.6; diamondOpacity = 0
        }
        DispatchQueue.main.async {
            withAnimation(.timingCurve(0.2, 0.7, 0.2, 1, duration: 1.1)) {
                frameScale = 1; frameOpacity = 1
            }
            withAnimation(.easeOut(duration: 0.9)) {
                diamondScale = 1; diamondOpacity = 1
            }
        }
    }
}

/// Menu-bar rendering of the Sightline mark: one colour, template image.
enum SightlineImage {
    static func make(on: Bool) -> NSImage {
        let size: CGFloat = 18
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let s = rect.width / 16
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * s, y: y * s) }
            let corners = NSBezierPath()
            for seg in [[p(2, 5.4), p(2, 2), p(5.4, 2)], [p(10.6, 2), p(14, 2), p(14, 5.4)],
                        [p(14, 10.6), p(14, 14), p(10.6, 14)], [p(5.4, 14), p(2, 14), p(2, 10.6)]] {
                corners.move(to: seg[0]); corners.line(to: seg[1]); corners.line(to: seg[2])
            }
            corners.lineWidth = (on ? 1.6 : 1.2) * s
            corners.lineCapStyle = .square
            NSColor.black.setStroke()
            corners.stroke()
            if on {
                let d = NSBezierPath()
                d.move(to: p(8, 4.6)); d.line(to: p(11.4, 8)); d.line(to: p(8, 11.4)); d.line(to: p(4.6, 8))
                d.close()
                NSColor.black.setFill()
                d.fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = on ? "Argo: something to address" : "Argo: nothing to address"
        return image
    }
}
