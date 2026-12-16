import ArgoCore
import SwiftUI

private struct RowFrames: PreferenceKey {
    static let defaultValue: [Item.ID: CGRect] = [:]
    static func reduce(value: inout [Item.ID: CGRect], nextValue: () -> [Item.ID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The scrolling list of items, with keyboard focus and the "1 new below" line.
struct ItemList: View {
    let model: AppModel

    @Environment(\.offscreen) private var offscreen
    @FocusState private var focus: Item.ID?
    @ViewState private var frames: [Item.ID: CGRect] = [:]
    @ViewState private var contentHeight: CGFloat = 0

    private var viewport: CGFloat { min(contentHeight, model.maxListHeight) }

    var body: some View {
        ScrollViewReader { proxy in
            scroller
                .frame(height: viewport > 0 ? viewport : nil)
                .coordinateSpace(name: "list")
                .onPreferenceChange(RowFrames.self) { value in
                    MainActor.assumeIsolated { frames = value; markVisibleSeen() }
                }
                .onPreferenceChange(ContentHeight.self) { value in
                    MainActor.assumeIsolated { contentHeight = value }
                }
                .overlay(alignment: .bottom) {
                    let below = outOfView(below: true)
                    if let first = below.first {
                        NewLine(count: below.count, below: true) { scroll(proxy, to: first, anchor: .bottom) }
                            .padding(.bottom, 6)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .overlay(alignment: .top) {
                    let above = outOfView(below: false)
                    if let first = above.first {
                        NewLine(count: above.count, below: false) { scroll(proxy, to: first, anchor: .top) }
                            .padding(.top, 6)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: model.unseen)
        }
    }

    @ViewBuilder private var scroller: some View {
        if offscreen {
            // ImageRenderer cannot draw NSScrollView: render the first screenful plainly.
            rows.frame(height: viewport > 0 ? viewport : nil, alignment: .top).clipped()
        } else {
            ScrollView(.vertical) { rows }
                .scrollIndicators(.automatic)
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(model.items) { item in
                ItemRow(item: item, now: model.now, fresh: model.fresh.contains(item.id),
                        isLast: item.id == model.items.last?.id, isFocused: focus == item.id,
                        onOpen: { model.open(item) },
                        onDone: { address(item.id) })
                    .id(item.id)
                    .focusable()
                    .focused($focus, equals: item.id)
                    .focusEffectDisabled()
                    .onKeyPress(keys: [.return, .delete, .deleteForward, "e", .upArrow, .downArrow]) { press in
                        handle(press.key, on: item.id)
                    }
                    .background(GeometryReader { g in
                        Color.clear.preference(key: RowFrames.self, value: [item.id: g.frame(in: .named("list"))])
                    })
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: -6)),
                        removal: .opacity))
            }
        }
        .background(GeometryReader { g in
            Color.clear.preference(key: ContentHeight.self, value: g.size.height)
        })
    }

    private func handle(_ key: KeyEquivalent, on id: Item.ID) -> KeyPress.Result {
        switch key {
        case .return:
            if let item = model.items.first(where: { $0.id == id }) { model.open(item) }
        case .delete, .deleteForward, "e":
            address(id)
        case .upArrow:
            move(from: id, by: -1)
        case .downArrow:
            move(from: id, by: 1)
        default:
            return .ignored
        }
        return .handled
    }

    private func move(from id: Item.ID, by step: Int) {
        guard let i = model.items.firstIndex(where: { $0.id == id }) else { return }
        let j = i + step
        if model.items.indices.contains(j) { focus = model.items[j].id }
    }

    /// Mark addressed and keep keyboard focus in the list (next item, else previous).
    private func address(_ id: Item.ID) {
        let hadFocus = focus == id
        if hadFocus, let i = model.items.firstIndex(where: { $0.id == id }) {
            let next = model.items.indices.contains(i + 1) ? model.items[i + 1].id
                : (i > 0 ? model.items[i - 1].id : nil)
            model.markAddressed(id)
            focus = next
        } else {
            model.markAddressed(id)
        }
    }

    private func outOfView(below: Bool) -> [Item.ID] {
        guard viewport > 0 else { return [] }
        return model.unseen.filter { id in
            guard let f = frames[id] else { return false }
            return below ? f.midY > viewport : f.midY < 0
        }
    }

    private func markVisibleSeen() {
        guard viewport > 0 else { return }
        let seen = model.unseen.filter { id in
            guard let f = frames[id] else { return false }
            return f.midY >= 0 && f.midY <= viewport
        }
        if !seen.isEmpty { model.markSeen(seen) }
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: Item.ID, anchor: UnitPoint) {
        withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(id, anchor: anchor) }
    }
}

/// "1 new below": a small floating line at the list's edge; click scrolls to the item.
private struct NewLine: View {
    let count: Int
    let below: Bool
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                SightlineGeometry.diamond
                    .fill(Theme.gold)
                    .frame(width: 10, height: 10)
                Text("\(count) new \(below ? "below" : "above")")
                    .font(Theme.ui(11.5, .semibold))
                    .foregroundStyle(hovering ? Theme.peacockDeep : Theme.peacock)
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Capsule().fill(Theme.surface))
            .overlay(Capsule().strokeBorder(Color(hex: 0x0C181E).opacity(0.14), lineWidth: 0.5))
            .shadow(color: Color(hex: 0x0C181E).opacity(0.14), radius: 4, y: 1.5)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(below ? "Scroll down to the new message" : "Scroll up to the new message")
    }
}
