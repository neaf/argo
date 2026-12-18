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
                    FoldedBar(model: model).fixedSize()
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
/// at a time, `PanelHeightAnimator`) the status strip stays on the panel's bottom edge instead of
/// where the content's final layout puts it. The second view is sized to the content's own
/// (ideal) size: that is the size the panel is fitted to (docs/SwiftUI rendering.md "Content laid
/// out at its final height").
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

/// The open window: header, then the setup card, the tips card or the list.
struct ArgoWindow: View {
    let model: AppModel
    private let shape = RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)

    var body: some View {
        VStack(spacing: 0) {
            Header(model: model)
            if let setup = model.setup {
                CardScroller(limit: model.maxCardHeight) { SetupCard(model: model, setup: setup) }
                StepStrip(step: setup.step)
            } else if let tips = model.tips {
                CardScroller(limit: model.maxCardHeight) { TipsCard(model: model) }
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
        // The note and the list share one place: marking the last row addressed, or Undo, cross-
        // fades them at the same height, instead of stacking both for the fade (which would grow
        // the window and shrink it again).
        ZStack(alignment: .top) {
            if model.rows.isEmpty {
                EmptyNote(signedOut: model.canSignIn && !model.statusOK)
                    .transition(.opacity)
            } else {
                ItemList(model: model)
                    .transition(.opacity)
            }
        }
        .layoutPriority(1)
        // Mid-glide, a panel taller than the content's layout leaves its extra height here, so
        // the status strip stays on the panel's bottom edge.
        Spacer(minLength: 0)
        // The hint after a row action shows inside the strip, so it never changes the list's or
        // the window's height.
        StatusStrip(model: model)
    }
}

/// The setup or tips card at its own height, scrolling inside `limit` when the panel sits too
/// low on the screen for all of it. The scroll view stays in place whatever the height, so the
/// address field keeps its focus and text when the card grows.
private struct CardScroller<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder var content: Content
    @Environment(\.offscreen) private var offscreen
    @ViewState private var height: CGFloat = 0

    var body: some View {
        if offscreen {
            // docs/SwiftUI rendering.md "`ImageRenderer` skips AppKit-backed views".
            content
        } else {
            ScrollView(.vertical) {
                content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollIndicators(height > limit + 1 ? .automatic : .never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: height > 0 ? min(height, limit) : nil)
        }
    }
}

/// Horizontal rule between bands.
struct Rule: View {
    var body: some View { Theme.rule.frame(height: 1) }
}

/// Shown under the header when Argo cannot see Slack, or the saved list has a problem: red lamp,
/// what happened, Sign in.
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

/// The empty list, opened by hand: three small dots pressed into the green, in one row's place.
private struct EmptyNote: View {
    let signedOut: Bool

    var body: some View {
        // As tall as the row it replaces, so marking the last row addressed (and Undo) leaves
        // the window's height and the status strip where they are.
        ZStack {
            RowHeight().hidden()
            HStack(spacing: Theme.emptyDot) {
                ForEach(0..<3, id: \.self) { _ in PressedDot() }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(signedOut ? "Not watching yet" : "Nothing to address")
    }
}

/// One dot of the empty note: a shade darker than the panel, darkest at its top, over a faint
/// lighter edge 1 px below it, so it reads as pressed in.
private struct PressedDot: View {
    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Theme.emptyDotTop, Theme.panel2], startPoint: .top, endPoint: .bottom))
            .background(Circle().fill(Theme.emptyDotEdge).offset(y: 0.5))
            .frame(width: Theme.emptyDot, height: Theme.emptyDot)
    }
}

/// The height of a list row with a two-line preview, from the row's own constants and fonts
/// (`ItemRow`): the name line, the where line and two preview lines inside the row insets.
private struct RowHeight: View {
    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: Theme.nameLine)
            Color.clear.frame(height: Theme.detailsLine).padding(.top, Theme.lineGap)
            Text(verbatim: "A\nA")
                .font(Theme.ui(Theme.previewFontSize))
                .lineSpacing(Theme.previewLeading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, Theme.previewLeading / 2)
                .padding(.top, Theme.previewGap)
        }
        .padding(.top, Theme.rowInsets.top)
        .padding(.bottom, Theme.rowInsets.bottom)
    }
}
