import ArgoCore
import SwiftUI

private struct RowFrames: PreferenceKey {
    static let defaultValue: [DisplayRow.ID: CGRect] = [:]
    static func reduce(value: inout [DisplayRow.ID: CGRect], nextValue: () -> [DisplayRow.ID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The scrolling list of rows, with the "1 new below" line. No selection: actions are buttons.
/// A plain `VStack`, not a lazy one: the list's height is measured from all its rows, and the
/// list stays at about 200 rows (one per DM conversation).
struct ItemList: View {
    let model: AppModel

    @Environment(\.offscreen) private var offscreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var frames: [DisplayRow.ID: CGRect] = [:]
    @ViewState private var contentHeight: CGFloat

    /// Starts at the height measured last time, so reopening the window lays the list out once
    /// at its real size instead of at full content height first.
    init(model: AppModel) {
        self.model = model
        _contentHeight = ViewState(initialValue: model.listContentHeight.start(for: model.rows.map(\.id)))
    }

    private var viewport: CGFloat { min(contentHeight, model.maxListHeight) }

    var body: some View {
        ScrollViewReader { proxy in
            scroller
                // Its own height is the viewport; while the panel's height glides it takes what
                // the panel leaves it (`PanelFill`): rows sliding up stay in view while the panel
                // shrinks, and a growing panel uncovers the rows below.
                .frame(minHeight: viewport > 0 ? 0 : nil, idealHeight: viewport > 0 ? viewport : nil,
                       maxHeight: viewport > 0 ? max(viewport, model.maxListHeight) : nil)
                .coordinateSpace(name: "list")
                .onPreferenceChange(RowFrames.self) { value in
                    MainActor.assumeIsolated { frames = value; markVisibleSeen() }
                }
                .onPreferenceChange(ContentHeight.self) { value in
                    MainActor.assumeIsolated {
                        // No animation of its own: the panel's height glides, and the list's
                        // height follows the panel frame by frame (`PanelFill`).
                        withAnimation(nil) { contentHeight = value }
                        // The list that Undo brings back starts at the height it had; a list of
                        // new rows after it emptied is measured from its rows (`KeptListHeight`).
                        model.listContentHeight.measured(value, rows: model.rows.map(\.id))
                    }
                }
                // A taller viewport can bring rows into view without moving any row.
                .onChange(of: viewport) { markVisibleSeen() }
                // The lines' own animation, kept on the overlays so a change of the unseen rows
                // never animates the list's frame.
                .overlay(alignment: .bottom) {
                    ZStack {
                        let below = outOfView(below: true)
                        if let first = below.first {
                            NewLine(count: below.count, below: true) { scroll(proxy, to: first, anchor: .bottom) }
                                .padding(.bottom, 8)
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }
                    }
                    .animation(lineMotion, value: model.presenter.unseen)
                }
                .overlay(alignment: .top) {
                    ZStack {
                        let above = outOfView(below: false)
                        if let first = above.first {
                            NewLine(count: above.count, below: false) { scroll(proxy, to: first, anchor: .top) }
                                .padding(.top, 8)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .animation(lineMotion, value: model.presenter.unseen)
                }
        }
    }

    private var lineMotion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.2) }

    @ViewBuilder private var scroller: some View {
        if offscreen {
            // ImageRenderer cannot draw NSScrollView: render the first screenful plainly
            // (docs/SwiftUI rendering.md "`ImageRenderer` skips AppKit-backed views").
            rows.frame(height: viewport > 0 ? viewport : nil, alignment: .top).clipped()
        } else {
            // No scroller while the rows fit: during a row's removal the content and the window
            // shrink a frame apart, and a scroller that flashes in narrows every row and
            // relayouts them (docs/SwiftUI rendering.md "Scroller flash on removal").
            ScrollView(.vertical) { rows }
                .scrollIndicators(contentHeight > model.maxListHeight + 1 ? .automatic : .never)
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(model.rows) { row in
                ItemRow(row: row, model: model, preview: model.preview(for: row),
                        arrival: model.presenter.arrivals[row.id],
                        isLast: row.id == model.rows.last?.id,
                        onOpen: { model.open(row) },
                        onDone: { model.markAddressed(row.id) })
                    .id(row.id)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: RowFrames.self, value: [row.id: g.frame(in: .named("list"))])
                    })
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: -4)),
                        removal: .opacity))
            }
        }
        .background(GeometryReader { g in
            Color.clear.preference(key: ContentHeight.self, value: g.size.height)
        })
    }

    private func outOfView(below: Bool) -> [DisplayRow.ID] {
        guard viewport > 0 else { return [] }
        let margin = Theme.seenMargin
        return model.presenter.unseen.filter { id in
            guard let f = frames[id] else { return false }
            return below ? f.minY > viewport - margin : f.maxY < margin
        }
    }

    private func markVisibleSeen() {
        guard viewport > 0 else { return }
        let margin = Theme.seenMargin
        let seen = model.presenter.unseen.filter { id in
            guard let f = frames[id] else { return false }
            return f.minY <= viewport - margin && f.maxY >= margin
        }
        if !seen.isEmpty { model.markSeen(seen) }
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: DisplayRow.ID, anchor: UnitPoint) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { proxy.scrollTo(id, anchor: anchor) }
    }
}

/// "1 new below": Slack's cyan badge floating at the list's edge; click scrolls to the row.
private struct NewLine: View {
    let count: Int
    let below: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Glyph.arrowDown
                    .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 10, height: 10)
                    .rotationEffect(.degrees(below ? 0 : 180))
                Text("\(count) new \(below ? "below" : "above")")
                    .font(Theme.ui(11.5, .bold))
            }
            .foregroundStyle(Theme.badgeInk)
            .padding(.horizontal, 11)
            .frame(height: 24)
            .background(Capsule().fill(Theme.badge))
            .shadow(color: Theme.shadowColor.opacity(0.4), radius: 7, y: 4)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(below ? "Scroll down to the new message" : "Scroll up to the new message")
    }
}
