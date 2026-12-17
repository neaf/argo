import AppKit
import ArgoCore
import SwiftUI

/// Root of the floating panel: the window, or the folded bar when collapsed or empty.
/// Reports its size so the panel can hug it, docked at its top-right corner.
struct ArgoRoot: View {
    let model: AppModel
    var onSize: (CGSize) -> Void = { _ in }

    var body: some View {
        PanelFill {
            Group {
                if model.showsPill {
                    PillView(model: model).fixedSize()
                } else {
                    ArgoWindow(model: model).fixedSize(horizontal: true, vertical: false)
                }
            }
            // Sized to the content's own height, so this is what the panel hugs.
            Color.clear
                .allowsHitTesting(false)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
        }
    }
}

/// Lays the content out at the panel's real height, so while the panel's height glides (a frame
/// at a time, `PanelHeightAnimator`) the status strip stays on its bottom edge
/// instead of where the content's final layout puts them. The second view is
/// sized to the content's own (ideal) size: that is the size the panel is fitted to.
private struct PanelFill: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: proposal.width ?? ideal.width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let ideal = content.sizeThatFits(.unspecified)
        let origin = CGPoint(x: bounds.minX, y: bounds.minY)
        content.place(at: origin, proposal: ProposedViewSize(width: ideal.width, height: bounds.height))
        subviews.dropFirst().forEach { $0.place(at: origin, proposal: ProposedViewSize(ideal)) }
    }
}

struct ArgoWindow: View {
    let model: AppModel
    private let shape = RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)

    var body: some View {
        VStack(spacing: 0) {
            Header(model: model)
            if let setup = model.setup {
                SetupCard(model: model, setup: setup)
                StepStrip(step: setup.step)
            } else if let tips = model.tips {
                TipsCard(model: model)
                if tips == .afterSetup { StepStrip(step: 3) }
            } else {
                list
            }
        }
        // Setup and tips keep their own height; the list takes the panel's (see `PanelFill`).
        .fixedSize(horizontal: false, vertical: model.setup != nil || model.tips != nil)
        .frame(width: Theme.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlayPreferenceValue(TipAnchors.self) { anchors in
            if model.tips != nil, model.setup == nil {
                TipLines(anchors: anchors)
            }
        }
        .foregroundStyle(Theme.ink)
        .background(shape.fill(Theme.panel))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.edge, lineWidth: 1))
    }

    @ViewBuilder private var list: some View {
        if model.showsBanner {
            Banner(model: model)
        }
        if model.rows.isEmpty {
            EmptyNote(signedOut: model.canSignIn && !model.statusOK)
        } else {
            ItemList(model: model)
                .layoutPriority(1)
        }
        // Mid-glide, a panel taller than the content's layout leaves its extra height here, so
        // the footer stays on the panel's bottom edge.
        Spacer(minLength: 0)
        // The status strip, on the panel's bottom edge (`PanelFill`). The hint after a row
        // action shows inside it, so it never changes the list's or the window's height.
        Readout(model: model)
    }
}

/// Horizontal rule between bands (`--rule`).
struct Rule: View {
    var body: some View { Theme.rule.frame(height: 1) }
}

/// The header strip, shared by the open window and the collapsed bar so collapsing reads as the
/// window folding up into its header: same height, mark and padding. Compact (collapsed) drops
/// the name and hugs the mark and what follows it, so the mark keeps its spot on screen.
struct HeaderBar<Trailing: View>: View {
    let model: AppModel
    var compact = false
    @ViewBuilder var trailing: Trailing

    static var height: CGFloat { 40 }

    var body: some View {
        HStack(spacing: 8) {
            Sightline(on: !model.rows.isEmpty, size: 18, sightToken: model.presenter.sightToken)
            if !compact {
                Text("Argo")
                    .font(Theme.ui(13, .bold))
                    .kerning(0.26)
                    .offset(y: -1)  // sits optically centred on the mark
                Spacer(minLength: 0)
            }
            trailing
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(width: compact ? nil : Theme.width, height: Self.height)
    }
}

/// Under 3 pt of travel is a click; more drags the panel. Measured in screen points, so the
/// window moving under the pointer does not feed back into the gesture.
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
                    if moving { drag?.end() } else { click() }
                    start = nil
                    moving = false
                })
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label)
            .accessibilityAction(.default) { click() }
    }
}

extension View {
    fileprivate func clickOrDrag(_ drag: PanelDrag?, label: String, click: @escaping () -> Void) -> some View {
        modifier(ClickOrDrag(drag: drag, label: label, click: click))
    }
}

/// Mark and name only; the list below is the whole story (no count). Click anywhere on it
/// to collapse, drag it to move the panel. The dash on the right hints at the click.
private struct Header: View {
    let model: AppModel
    @ViewState private var hovering = false

    var body: some View {
        HeaderBar(model: model) {
            Glyph.collapse
                .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .frame(width: 12, height: 12)
                .frame(width: 18, height: 18)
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

/// Shown under the header when Argo cannot see Slack: red lamp, what happened, Sign in.
private struct Banner: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 9) {
            Lamp(ok: false, ring: false)
            message
                .font(Theme.ui(12))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.canSignIn {
                Button("Sign in", action: model.signIn)
                    .buttonStyle(OutlineButtonStyle())
            }
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 10))
        .background(Theme.bannerBad)
        .overlay(alignment: .bottom) { Rule() }
    }

    private var message: Text {
        // A problem with the saved list alone leaves the rows current.
        let rest = model.rows.isEmpty || model.statusOK ? "" : " The list below is from the last check."
        if model.isSignedOut {
            return Text(UserMessage.signedOut.text).fontWeight(.bold)
                + Text(rest).foregroundStyle(Theme.ink2)
        }
        // Every sentence comes from `UserMessage`.
        return Text(model.errorText ?? UserMessage.slackUnreachable.text).fontWeight(.bold)
            + Text(rest).foregroundStyle(Theme.ink2)
    }
}

private struct EmptyNote: View {
    let signedOut: Bool

    var body: some View {
        VStack(spacing: 2) {
            Text(signedOut ? "Not watching yet" : "Nothing to address")
                .font(Theme.ui(13, .bold))
            Text(signedOut ? "Sign in to Slack and mentions and direct messages to you show up here."
                           : "Mentions and direct messages to you show up here.")
                .font(Theme.ui(12.5))
                .foregroundStyle(Theme.ink2)
                .lineSpacing(3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(EdgeInsets(top: 22, leading: 16, bottom: 24, trailing: 16))
        .frame(maxWidth: .infinity)
    }
}

/// The status strip's last cell during the hint: "Undo ⌘Z", the whole cell the click target,
/// lit like a row on hover.
private struct UndoCell: View {
    let undo: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: undo) {
            HStack(spacing: 6) {
                Text("Undo").fontWeight(.bold).foregroundStyle(Theme.ink)
                Text("⌘Z").foregroundStyle(Theme.ink3)
            }
            .padding(EdgeInsets(top: 7, leading: 12, bottom: 6, trailing: 12))  // the strip's cells
            .frame(maxHeight: .infinity)
            .background(hovering ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Undo (⌘Z)")
        .accessibilityLabel("Undo")
    }
}

extension View {
    /// Keeps the view's space but draws nothing and takes no clicks.
    @ViewBuilder fileprivate func hidden(_ hide: Bool) -> some View {
        if hide { hidden() } else { self }
    }
}

/// The status strip: link state with its lamp, last check, oldest waiting. After a row action
/// the hint takes its place for a few seconds: the first two cells merge
/// into the message, and the last cell becomes Undo (empty when there is nothing to undo).
/// The two cross-fade in place; both are one line in the same type and padding, so the
/// strip's size never changes and nothing else moves.
private struct Readout: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The hint shows until it starts fading; then the readout cross-fades back.
    private var hinting: Bool { model.hint.map { !$0.fading } ?? false }

    var body: some View {
        ZStack {
            readout
                .opacity(hinting ? 0 : 1)
                .allowsHitTesting(!hinting)
                .accessibilityHidden(hinting)
            hint
                .opacity(hinting ? 1 : 0)
                .allowsHitTesting(hinting)
                .accessibilityHidden(!hinting)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15),
                   value: hinting)
        .font(Theme.mono(11))
        .monospacedDigit()
        .foregroundStyle(Theme.ink2)
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.panel2)
        .overlay(alignment: .top) { Rule() }
    }

    private var readout: some View {
        HStack(spacing: 0) {
            cell {
                Lamp(ok: model.statusOK)
                Text(stateText).fontWeight(.bold).foregroundStyle(Theme.ink)
            }
            .padding(.leading, 2)   // lamp on the rows' 14 pt edge
            divider
            cell {
                Text(checkLabel) + Text(checkTime).fontWeight(.bold).foregroundStyle(Theme.ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            divider
            oldestCell
        }
    }

    /// "Marked addressed: Maya Okafor" reads like the strip's own cells: the label, then the
    /// name in bold, from the rows' 14 pt edge; Undo (⌘Z) fills the last cell.
    private var hint: some View {
        HStack(spacing: 0) {
            cell {
                hintText.truncationMode(.tail)
            }
            .padding(.leading, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            divider
            // Nothing to undo ("Back in the list"): the last cell stays empty.
            UndoCell(undo: model.undo)
                .hidden(model.hint?.undo == nil)
        }
    }

    private var hintText: Text {
        let message = model.hint?.message ?? ""
        guard let colon = message.range(of: ": ") else {
            return Text(message).fontWeight(.bold).foregroundStyle(Theme.ink)
        }
        return Text(message[..<colon.upperBound])
            + Text(message[colon.upperBound...]).fontWeight(.bold).foregroundStyle(Theme.ink)
    }

    private var oldestCell: some View {
        cell {
            Text("Oldest ") + Text(oldest).fontWeight(.bold).foregroundStyle(Theme.ink)
        }
    }

    private func cell<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) { content() }
            .padding(EdgeInsets(top: 7, leading: 12, bottom: 6, trailing: 12))  // text 1 pt lower
    }

    private var divider: some View { Theme.rule.frame(width: 1) }

    private var stateText: String {
        switch model.status {
        case .ok(let d) where d == .distantPast: "Checking"
        case .ok: "Connected"
        case .signedOut: "Signed out"
        case .error: "No link"
        }
    }
    private var checkLabel: String { model.statusOK ? "Checked " : "Last check " }
    private var checkTime: String { model.lastCheck.map(RowLabels.seconds) ?? "—" }
    private var oldest: String {
        model.rows.first.map { RowLabels.age($0.oldest, now: model.now) } ?? "none"
    }
}

/// Folded: the header bar narrowed to the mark and the count (+ red lamp when Argo can't see
/// Slack), pinned at the panel's top-right anchor. Click expands, drag moves. With nothing to
/// address it is the same bar, dimmed: the mark's empty frame and a hollow 0 in the count's
/// place, so the bar keeps its size and the count lands where the 0 was.
struct PillView: View {
    let model: AppModel
    /// Draw the hover state (offscreen rendering only).
    var previewHover = false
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
        .animation(.easeOut(duration: 0.25), value: hover)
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
