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
    /// Publishes this view's bounds under `id` for the tips card's lines; nil publishes nothing.
    func tipAnchor(_ id: String?) -> some View {
        anchorPreference(key: TipAnchors.self, value: .bounds) { anchor in id.map { [$0: anchor] } ?? [:] }
    }
}

/// The tips card: five labels, each tied by a thin line to its control. The menu-bar tips point
/// at Argo's icon in a drawn menu bar (the app can't know where its real icon sits); the others
/// at the header's fold dash and one real row's two parts, from their published bounds.
struct TipsCard: View {
    let model: AppModel

    /// Lanes, in points from the window's left edge: where each vertical line runs. They keep
    /// each label clear of its line; the lines themselves follow the controls' bounds.
    static let iconLane = MenuBarSketch.iconMidX
    /// The header's fold dash: centred in its mark-sized frame at the header's trailing edge.
    static let dashLane = Theme.width - Theme.headerTrailing - Theme.markSize / 2
    /// The card's row: the middle of its Mark addressed cell, and 40 pt left of it, in the
    /// message part.
    static let doneLane = Theme.width - Theme.cardPadding - Theme.cellWidth / 2
    static let openLane = doneLane - 40
    static let labelLeft: CGFloat = Theme.cardPadding

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("How to use Argo")
                .font(Theme.ui(15, .bold))
                .frame(height: MenuBarSketch.height)
                .padding(.bottom, 4)
            // The header first; the drawn menu bar sits below it so the
            // header's line and the menu-bar lines never cross.
            Tip(id: "dash", title: "Click the header",
                text: "Collapses Argo into a small bar. Drag the header to move Argo.", lane: Self.dashLane)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                MenuBarSketch()
            }
            .padding(.top, 14)
            .padding(.bottom, 4)
            Tip(id: "icon1", title: "Click the Argo icon", text: "In the menu bar. Collapses or expands this window.",
                lane: Self.iconLane)
            Tip(id: "icon2", title: "Right-click or Option-click it", text: "Opens the Argo menu.", lane: Self.iconLane)
            let row = model.rows.first ?? Self.sampleRow(now: model.now)
            ItemRow(row: row, model: model, preview: model.preview(for: row), arrival: nil, isLast: true,
                    anchorsActions: true, onOpen: {}, onDone: {})
                .allowsHitTesting(false)  // the row is real, but its buttons do nothing here
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.ruleStrong, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(.top, 40)
                .padding(.bottom, 2)
                .accessibilityHidden(true)
            Tip(id: "open", title: "Click a row", text: "Opens the message in Slack.", lane: Self.openLane)
            Tip(id: "done", title: "Mark addressed", text: "Removes the item from the list. ⌘Z brings it back.",
                lane: Self.doneLane)
            Actions(note: "Show Tips in the menu opens this again.") {
                Button("Show my list", action: model.closeTips).buttonStyle(PrimaryButtonStyle())
            }
            .padding(.top, 28)
        }
        .padding(Theme.cardPadding)
        .frame(width: Theme.width, alignment: .leading)
    }

    /// Shown when nothing waits yet, so the row tips still point at real buttons. Always ten
    /// minutes older than the time the ages are drawn for, so its age stays put.
    static func sampleRow(now: Date) -> DisplayRow {
        let item = Item(channelId: "D0SAMPLE", channelName: nil, ts: "0", threadTs: nil, kind: .dm,
                        authorId: "U0SAMPLE", authorName: "A message to you", participants: [],
                        date: now.addingTimeInterval(-600),
                        text: "Mentions and direct messages to you show up in rows like this one.", permalink: nil)
        return DisplayRow(id: "sample", kind: .dm, messages: [item])
    }
}

/// A drawn corner of the macOS menu bar, with Argo's icon, for the two menu-bar tips
/// to point at. Faded at its left and inset in the card, so it reads as a picture, not a real bar.
struct MenuBarSketch: View {
    static let height: CGFloat = 24
    /// Trailing space after Argo's icon: Wi-Fi, battery, clock and the gaps between them.
    static let afterIcon: CGFloat = 12 + 16 + 12 + 25 + 12 + 58 + 10
    /// The icon's centre, in points from the window's left edge.
    static let iconMidX: CGFloat = Theme.width - Theme.cardPadding - afterIcon - Theme.markSize / 2

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 44)
            MenuMark()
                .frame(width: Theme.markSize, height: Theme.markSize)
                .tipAnchor("menuIcon")
            Color.clear.frame(width: 12)  // the same gap as between Wi-Fi and battery
            Image(systemName: "wifi")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 16)
            Color.clear.frame(width: 12)
            Image(systemName: "battery.75percent")
                .font(.system(size: 14))
                .frame(width: 25)
            Color.clear.frame(width: 12)
            Text("Thu 10:42")
                .font(.system(size: 12.5, weight: .medium))
                .fixedSize()
                .frame(width: 58, alignment: .trailing)
            Color.clear.frame(width: 10)
        }
        .foregroundStyle(Color.white.opacity(0.94))
        .frame(height: Self.height)
        .background(Color.black.opacity(0.26))
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.22)],
                             startPoint: .leading, endPoint: .trailing))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// The Sightline mark as the menu bar draws it: one colour, template style, something waiting.
private struct MenuMark: View {
    var body: some View {
        ZStack {
            SightlineGeometry.corners
                .stroke(style: StrokeStyle(lineWidth: 1.6 * Theme.markSize / 16, lineCap: .square))
            SightlineGeometry.diamond
        }
    }
}

/// A bold title and a short line, kept left of its line's lane.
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

/// The leader lines: 1 pt cyan with a dark halo, a dot on the control.
struct TipLines: View {
    let anchors: [String: Anchor<CGRect>]

    var body: some View {
        GeometryReader { proxy in
            let r = { (id: String) in anchors[id].map { proxy[$0] } }
            let routes = Self.routes(label: r)
            ZStack {
                ForEach(Array(routes.enumerated()), id: \.offset) { _, route in
                    let path = Path { p in p.addLines(route.points) }
                    path.stroke(Theme.badgeInk, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    path.stroke(Theme.badge, style: StrokeStyle(lineWidth: 1, lineJoin: .round))
                    if let start = route.points.first {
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
    }

    /// Each label's line, from its control to just right of the label's title.
    static func routes(label r: (String) -> CGRect?) -> [Route] {
        func end(_ id: String) -> CGPoint? {
            r("tl-" + id).map { CGPoint(x: $0.maxX + 6, y: $0.midY.rounded() + 0.5) }
        }
        var out: [Route] = []
        if let icon = r("menuIcon") {
            // Both menu-bar tips start under the drawn icon's highlight and share its lane.
            let x = icon.midX.rounded() + 0.5
            let top = CGPoint(x: x, y: icon.midY + 10)
            for id in ["icon1", "icon2"] {
                if let e = end(id) { out.append(Route(points: [top, CGPoint(x: x, y: e.y), e])) }
            }
        }
        if let dash = r("dash"), let e = end("dash") {
            let lx = dash.midX.rounded() + 0.5
            out.append(Route(points: [CGPoint(x: lx, y: dash.maxY - 2), CGPoint(x: lx, y: e.y), e]))
        }
        // The row's two parts: each line starts in its part's bottom padding, the message part's
        // on its lane (`TipsCard.openLane`), the cell's under its check.
        if let open = r("open-row"), let e = end("open") {
            // The message part ends at the cell's 1 pt line.
            let cellMid = open.maxX + 1 + Theme.cellWidth / 2
            let lx = (cellMid - (TipsCard.doneLane - TipsCard.openLane)).rounded() + 0.5
            let y = open.maxY - Theme.rowInsets.bottom / 2
            out.append(Route(points: [CGPoint(x: lx, y: y), CGPoint(x: lx, y: e.y), e]))
        }
        if let done = r("done-cell"), let e = end("done") {
            let lx = done.midX.rounded() + 0.5
            let y = done.maxY - Theme.rowInsets.bottom / 2
            out.append(Route(points: [CGPoint(x: lx, y: y), CGPoint(x: lx, y: e.y), e]))
        }
        return out
    }
}
