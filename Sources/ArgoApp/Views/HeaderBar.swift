import AppKit
import ArgoCore
import SwiftUI

/// The header strip, shared by the open window and the folded bar so folding reads as the
/// window folding up into its header: same height, mark and padding. Compact (folded) drops
/// the name and hugs the mark and what follows it, so the mark keeps its spot on screen.
struct HeaderBar<Trailing: View>: View {
    let model: AppModel
    var compact = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Sightline(on: !model.rows.isEmpty, size: Theme.markSize, sightToken: model.presenter.sightToken)
            if !compact {
                Text("Argo")
                    .font(Theme.ui(13, .bold))
                    .kerning(0.26)
                    .offset(y: -1)  // sits optically centred on the mark
                Spacer(minLength: 0)
            }
            trailing
        }
        .padding(.leading, Theme.headerLeading)
        .padding(.trailing, Theme.headerTrailing)
        .frame(width: compact ? nil : Theme.width, height: Theme.headerHeight)
    }
}

/// Under 3 pt of travel is a click; more drags the panel. Measured in screen points, so the
/// window moving under the pointer does not feed back into the gesture (docs/SwiftUI
/// rendering.md "Dragging the panel").
private struct ClickOrDrag: ViewModifier {
    let drag: PanelDrag?
    let label: String
    let click: () -> Void
    @ViewState private var start: NSPoint?
    @ViewState private var moving = false

    func body(content: Content) -> some View {
        content
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    let p = NSEvent.mouseLocation
                    // A cancelled press may never reach `onEnded`: a mouse-down always starts
                    // over, so the next press never measures from the old point.
                    if NSApp.currentEvent?.type == .leftMouseDown { reset() }
                    guard let s = start else { start = p; return }
                    let d = CGSize(width: p.x - s.x, height: p.y - s.y)
                    if !moving {
                        guard WindowRules.isDrag(d) else { return }
                        moving = true
                        drag?.begin()
                    }
                    drag?.move(d)
                }
                .onEnded { _ in
                    let wasMoving = moving
                    start = nil
                    moving = false
                    if wasMoving { drag?.end() } else { click() }
                })
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label)
            .accessibilityAction(.default) { click() }
    }

    /// Ends a drag left open by a press that was cancelled, and forgets its start.
    private func reset() {
        if moving { drag?.end() }
        start = nil
        moving = false
    }
}

extension View {
    fileprivate func clickOrDrag(_ drag: PanelDrag?, label: String, click: @escaping () -> Void) -> some View {
        modifier(ClickOrDrag(drag: drag, label: label, click: click))
    }
}

/// Mark and name only; the list below is the whole story (no count). Click anywhere on it
/// to fold, drag it to move the panel. The dash on the right hints at the click.
struct Header: View {
    let model: AppModel
    @ViewState private var hovering = false

    var body: some View {
        HeaderBar(model: model) {
            Glyph.collapse
                .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .frame(width: 12, height: 12)
                .frame(width: Theme.markSize, height: Theme.markSize)
                .foregroundStyle(hovering ? Theme.ink : Theme.ink3)
                .opacity(hovering ? 1 : 0.55)
                .tipAnchor("dash")  // the tips card's "Click the header" line ends here
        }
        .background(hovering ? Theme.hover : Theme.panel2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .clickOrDrag(model.panelDrag, label: "Collapse Argo", click: model.collapse)
        .help("Click to collapse, drag to move")
        .overlay(alignment: .bottom) { Rule() }
    }
}

/// Folded: the header bar narrowed to the mark and the count (+ red lamp when Argo can't see
/// Slack), pinned at the panel's top-right anchor. Click expands, drag moves. With nothing to
/// address it is the same bar, dimmed: the mark's empty frame and a hollow 0 in the count's
/// place, so the bar keeps its size and the count lands where the 0 was.
struct FoldedBar: View {
    let model: AppModel
    /// Draw the hover state (offscreen rendering only).
    var previewHover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false
    private let shape = RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)

    var body: some View {
        let n = model.rows.count
        let empty = model.showsEmptyBar
        let hover = hovering || previewHover
        HeaderBar(model: model, compact: true) {
            if !model.statusOK {
                Lamp(ok: false, ring: false)
                    .help(model.isSignedOut ? "Signed out of Slack" : "Can't check Slack")
            }
            if n > 0 {
                CountBadge(count: n, size: 12, height: 18)
            } else if empty {
                ZeroBadge()
            }
        }
        .foregroundStyle(Theme.ink)
        .background(shape.fill(hover ? Theme.hover : Theme.panel2))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.edge, lineWidth: 1))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: hover)
        // The dimmed look is set at once, as the bar with items changes, with no fade: outside
        // the hover animation.
        .opacity(empty ? (hover ? 0.85 : 0.5) : 1)
        .animation(nil, value: empty)  // not even under an arrival's animation
        .contentShape(shape)
        .onHover { hovering = $0 }
        .clickOrDrag(model.panelDrag,
                     label: empty ? "Argo: nothing to address. Expand"
                         : n > 0 ? "Argo: \(n) to address. Expand" : "Argo. Expand",
                     click: model.expand)
        .help(empty ? "Nothing to address. Click to expand, drag to move" : "Click to expand, drag to move")
    }
}

/// The count's place while nothing waits: a hollow 0 the size of the count badge.
private struct ZeroBadge: View {
    var body: some View {
        Text("0")
            .font(Theme.ui(12, .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.ink3)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .overlay(Capsule().strokeBorder(Theme.ink3.opacity(0.7), lineWidth: 1))
    }
}
