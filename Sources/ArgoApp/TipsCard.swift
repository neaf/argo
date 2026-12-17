import ArgoCore
import SwiftUI

/// Where each tip label and its control sit, for the leader lines (window coordinates).
struct TipAnchors: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func tipAnchor(_ id: String) -> some View {
        anchorPreference(key: TipAnchors.self, value: .bounds) { [id: $0] }
    }
}

/// The tips card (D-setup-4, R23): five labels, each tied by a thin line to its control, as on
/// aura's "How to read it". Lines go up to the window's top edge under the menu-bar icon (the
/// window can't draw on the menu bar), to the header's fold mark, and to one real row's buttons.
struct TipsCard: View {
    let model: AppModel

    /// Lanes, in points from the window's left edge: where each vertical line runs.
    static func iconLane(_ x: CGFloat?) -> CGFloat { min(max(x ?? 255, 200), 330) }
    static let dashLane = Theme.width - 12 - 9            // header padding, 18 pt mark frame
    static let openLane = Theme.width - 14 - 1 - 8 - 13   // card padding, box edge, row padding, half a button
    static let doneLane = Theme.width - 14 - 1 - 8 + 6    // right of the Mark addressed button
    static let labelLeft: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("How to use Argo")
                .font(Theme.ui(15, .bold))
                .padding(.bottom, 4)
            let icon = Self.iconLane(model.menuIconX)
            Tip(id: "icon1", title: "Click the Argo icon", text: "In the menu bar. Collapses or expands this window.", lane: icon)
            Tip(id: "icon2", title: "Right-click or Option-click it", text: "Opens the Argo menu.", lane: icon)
            Tip(id: "dash", title: "Click the header",
                text: "Collapses Argo into a small bar. Drag the header to move Argo.", lane: Self.dashLane)
            ItemRow(row: model.rows.first ?? Self.sampleRow, model: model, fresh: nil, isLast: true,
                    onOpen: {}, onDone: {})
                .allowsHitTesting(false)  // the row is real, but its buttons do nothing here
                .tipAnchor("row")
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.ruleStrong, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(.top, 12)
                .padding(.bottom, 2)
                .accessibilityHidden(true)
            Tip(id: "open", title: "Open in Slack", text: "Opens the message in Slack.", lane: Self.openLane)
            Tip(id: "done", title: "Mark addressed", text: "Removes the item from the list. ⌘Z brings it back.",
                lane: Self.doneLane)
            Actions(note: "Show Tips in the menu opens this again.") {
                Button("Show my list", action: model.closeTips).buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(14)
        .frame(width: Theme.width, alignment: .leading)
    }

    /// Shown when nothing waits yet, so the row tips still point at real buttons.
    static let sampleRow: DisplayRow = {
        let item = Item(channelId: "D0SAMPLE", channelName: nil, ts: "0", threadTs: nil, kind: .dm,
                        authorId: "U0SAMPLE", authorName: "A message to you", participants: [],
                        date: Date().addingTimeInterval(-600),
                        text: "Mentions and direct messages to you show up in rows like this one.", permalink: nil)
        return DisplayRow(id: "sample", kind: .dm, messages: [item])
    }()
}

/// `.tl`: a bold title and a short line, kept left of its line's lane.
private struct Tip: View {
    let id: String
    let title: String
    let text: String
    let lane: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(Theme.ui(12.5, .semibold))
                .foregroundStyle(Theme.ink)
                .tipAnchor("tl-" + id)
            Text(text)
                .font(Theme.ui(11.5))
                .foregroundStyle(Theme.ink2)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: lane - TipsCard.labelLeft - 12, alignment: .leading)
        .padding(.top, 9)
        .accessibilityElement(children: .combine)
    }
}

/// The leader lines: 1 pt cyan with a dark halo, a dot on the control, an arrow at the top edge.
struct TipLines: View {
    let anchors: [String: Anchor<CGRect>]
    let iconX: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let r = { (id: String) in anchors[id].map { proxy[$0] } }
            let routes = Self.routes(label: r, iconLane: TipsCard.iconLane(iconX))
            ZStack {
                ForEach(Array(routes.enumerated()), id: \.offset) { _, route in
                    let path = Path { p in p.addLines(route.points) }
                    path.stroke(Theme.badgeInk, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    path.stroke(Theme.badge, style: StrokeStyle(lineWidth: 1, lineJoin: .round))
                    if route.arrow, let top = route.points.first {
                        Path { p in
                            p.move(to: CGPoint(x: top.x - 3.5, y: top.y + 5))
                            p.addLine(to: top)
                            p.addLine(to: CGPoint(x: top.x + 3.5, y: top.y + 5))
                        }
                        .stroke(Theme.badge, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                    } else if let start = route.points.first {
                        Circle().fill(Theme.badge)
                            .overlay(Circle().stroke(Theme.badgeInk, lineWidth: 1))
                            .frame(width: 5, height: 5)
                            .position(start)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    struct Route {
        var points: [CGPoint]
        var arrow = false
    }

    /// Each label's line, from its control to just right of the label's title.
    static func routes(label r: (String) -> CGRect?, iconLane: CGFloat) -> [Route] {
        func end(_ id: String) -> CGPoint? {
            r("tl-" + id).map { CGPoint(x: $0.maxX + 6, y: $0.midY.rounded() + 0.5) }
        }
        var out: [Route] = []
        let x = iconLane.rounded() + 0.5
        for id in ["icon1", "icon2"] {
            if let e = end(id) { out.append(Route(points: [CGPoint(x: x, y: 2), CGPoint(x: x, y: e.y), e], arrow: true)) }
        }
        if let dash = r("dash"), let e = end("dash") {
            let lx = dash.midX.rounded() + 0.5
            out.append(Route(points: [CGPoint(x: lx, y: dash.maxY - 2), CGPoint(x: lx, y: e.y), e]))
        }
        if let row = r("row") {
            // ItemRow's buttons: 26 pt, 8 pt from the row's right edge, the first 9 pt from its top.
            let done = CGRect(x: row.maxX - 8 - 26, y: row.minY + 9, width: 26, height: 26)
            let open = done.offsetBy(dx: 0, dy: 30)
            if let e = end("open") {
                let lx = open.midX.rounded() + 0.5
                out.append(Route(points: [CGPoint(x: lx, y: open.maxY), CGPoint(x: lx, y: e.y), e]))
            }
            if let e = end("done") {
                let lane = (done.maxX + 6).rounded() + 0.5
                let y = done.midY.rounded() + 0.5
                out.append(Route(points: [CGPoint(x: done.maxX, y: y), CGPoint(x: lane, y: y), CGPoint(x: lane, y: e.y), e]))
            }
        }
        return out
    }
}
