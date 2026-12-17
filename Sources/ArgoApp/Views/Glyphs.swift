import AppKit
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

func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

/// The window's small line glyphs, in 12 or 10 pt view boxes.
enum Glyph {
    static let check = VectorIcon(viewBox: CGSize(width: 12, height: 12)) { p in
        p.move(to: pt(2.5, 6.3)); p.addLine(to: pt(4.8, 8.5)); p.addLine(to: pt(9.5, 3.5))
    }

    static let open = VectorIcon(viewBox: CGSize(width: 12, height: 12)) { p in
        p.move(to: pt(5, 2.5)); p.addLine(to: pt(2.5, 2.5)); p.addLine(to: pt(2.5, 9.5))
        p.addLine(to: pt(9.5, 9.5)); p.addLine(to: pt(9.5, 7))
        p.move(to: pt(7, 2.5)); p.addLine(to: pt(9.5, 2.5)); p.addLine(to: pt(9.5, 5))
        p.move(to: pt(9.5, 2.5)); p.addLine(to: pt(5.5, 6.5))
    }

    static let collapse = VectorIcon(viewBox: CGSize(width: 12, height: 12)) { p in
        p.move(to: pt(2.5, 6)); p.addLine(to: pt(9.5, 6))
    }

    /// "1 new below" arrow.
    static let arrowDown = VectorIcon(viewBox: CGSize(width: 10, height: 10)) { p in
        p.move(to: pt(5, 1.5)); p.addLine(to: pt(5, 8.5))
        p.move(to: pt(2, 5.5)); p.addLine(to: pt(5, 8.5)); p.addLine(to: pt(8, 5.5))
    }
}

/// Sightline mark geometry (view box 16×16): the one shape for the window's mark, the menu-bar
/// icon and the tips card's drawn menu bar.
enum SightlineGeometry {
    static let corners = VectorIcon(viewBox: CGSize(width: 16, height: 16)) { p in
        p.move(to: pt(2, 5.4)); p.addLine(to: pt(2, 2)); p.addLine(to: pt(5.4, 2))
        p.move(to: pt(10.6, 2)); p.addLine(to: pt(14, 2)); p.addLine(to: pt(14, 5.4))
        p.move(to: pt(14, 10.6)); p.addLine(to: pt(14, 14)); p.addLine(to: pt(10.6, 14))
        p.move(to: pt(5.4, 14)); p.addLine(to: pt(2, 14)); p.addLine(to: pt(2, 10.6))
    }
    static let diamond = VectorIcon(viewBox: CGSize(width: 16, height: 16)) { p in
        p.move(to: pt(8, 4.8)); p.addLine(to: pt(11.2, 8)); p.addLine(to: pt(8, 11.2))
        p.addLine(to: pt(4.8, 8)); p.closeSubpath()
    }
}

/// Four viewfinder corners; a diamond inside while something waits.
/// Bumping `sightToken` plays the arrival: the frame closes in once, the diamond fades in.
struct Sightline: View {
    let on: Bool
    var size: CGFloat = 18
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
                .stroke(Theme.ink2, style: StrokeStyle(lineWidth: (on ? 1.6 : 1.3) * unit, lineCap: .square))
                .scaleEffect(frameScale)
                .opacity(frameOpacity)
            if on {
                SightlineGeometry.diamond
                    .fill(Theme.ink)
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
            frameScale = 1.2; frameOpacity = 0.4
            diamondScale = 0.5; diamondOpacity = 0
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

/// Menu-bar rendering of the Sightline mark: one colour, template image, drawn from
/// `SightlineGeometry`. The empty frame's stroke is 1.2 units here, 1.3 in the window.
enum SightlineImage {
    static func make(on: Bool) -> NSImage {
        let size: CGFloat = 18
        // Flipped, so the context's y runs down like the geometry's view box.
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(SightlineGeometry.corners.path(in: rect).cgPath)
            ctx.setLineWidth((on ? 1.6 : 1.2) * rect.width / 16)
            ctx.setLineCap(.square)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.strokePath()
            if on {
                ctx.addPath(SightlineGeometry.diamond.path(in: rect).cgPath)
                ctx.setFillColor(NSColor.black.cgColor)
                ctx.fillPath()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = on ? "Argo: something to address" : "Argo: nothing to address"
        return image
    }
}
