import AppKit
import ArgoCore
import SwiftUI

/// One row: a DM conversation or a mention. Grid: photo | text | actions.
/// A click anywhere else on the row opens it in Slack.
struct ItemRow: View {
    let row: DisplayRow
    let model: AppModel
    /// Parsed when the message reached the list (`AppModel.preview(for:)`), never here.
    let preview: MessagePreview
    let arrival: ListPresenter.Arrival?
    let isLast: Bool
    /// Publishes the action buttons' bounds for the tips card's leader lines.
    let anchorsActions: Bool
    let onOpen: () -> Void
    let onDone: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false
    @ViewState private var washOn: Bool
    @ViewState private var tagOn: Bool

    init(row: DisplayRow, model: AppModel, preview: MessagePreview, arrival: ListPresenter.Arrival?, isLast: Bool,
         anchorsActions: Bool = false, onOpen: @escaping () -> Void, onDone: @escaping () -> Void) {
        self.row = row
        self.model = model
        self.preview = preview
        self.arrival = arrival
        self.isLast = isLast
        self.anchorsActions = anchorsActions
        self.onOpen = onOpen
        self.onDone = onDone
        // Used only when SwiftUI first creates the row; a later arrival of the same row replays
        // through `replay` (docs/SwiftUI rendering.md "View state").
        _washOn = ViewState(initialValue: arrival != nil)
        _tagOn = ViewState(initialValue: arrival != nil)
    }

    /// Under Reduce Motion the marks show while the arrival lasts and drop at its end, unanimated.
    private var washShown: Bool { reduceMotion ? arrival != nil : washOn }
    private var tagShown: Bool { reduceMotion ? arrival != nil : tagOn }

    var body: some View {
        let name = RowLabels.name(row)
        let stale = !model.statusOK
        HStack(alignment: .top, spacing: 11) {
            RowAvatar(row: row, model: model, hovering: hovering)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    HStack(spacing: 7) {
                        Text(name)
                            .font(Theme.ui(13, .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if tagShown { NewTag().transition(.opacity) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(RowLabels.age(row.oldest, now: model.now))
                        .font(Theme.mono(11))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink2)
                        .fixedSize()
                        .help("Waiting")
                }
                .frame(height: 17)
                HStack(alignment: .center, spacing: 6) {
                    Chip(kind: row.kind)
                    whereText
                        .font(Theme.ui(11.5))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                    if row.count > 1 {
                        Text("\(row.count) msgs")
                            .font(Theme.mono(10.5))
                            .monospacedDigit()
                            .foregroundStyle(Theme.ink3)
                            .fixedSize()
                            .padding(.leading, 3)
                            .help("Messages waiting")
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 15)
                .padding(.top, 3)
                if !preview.isEmpty {
                    previewText
                        .font(Theme.ui(12.5))
                        .lineSpacing(2.2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 7)
                }
                if let code = preview.snippet {
                    Snippet(code: code)
                        .padding(.top, 7)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: Theme.actionGap) {
                Button(action: onDone) {
                    Glyph.check
                        .stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                        .frame(width: 13, height: 13)
                }
                .buttonStyle(RowActionStyle(done: true))
                .tipAnchor(anchorsActions ? "done-button" : nil)
                .help("Mark addressed")
                .accessibilityLabel("Mark addressed: \(name)")
                Button(action: onOpen) {
                    Glyph.open
                        .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 11, height: 11)
                }
                .buttonStyle(RowActionStyle())
                .tipAnchor(anchorsActions ? "open-button" : nil)
                .help("Open in Slack")
                .accessibilityLabel("Open in Slack")
            }
        }
        .padding(Theme.rowInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(stale ? 0.62 : 1)
        .background {
            ZStack {
                Theme.hover.opacity(hovering ? 1 : 0)
                Theme.ink.opacity(washShown ? 0.09 : 0)
            }
        }
        .overlay(alignment: .bottom) {
            if !isLast { Rule() }
        }
        .contentShape(Rectangle())
        // A click anywhere but the two buttons opens the row; the buttons take their own clicks.
        .onTapGesture(perform: onOpen)
        .onHover(perform: hover)
        .onAppear(perform: settle)
        .onDisappear { hover(false) }
        .onChange(of: arrival?.generation) { _, generation in
            if generation != nil { replay() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(RowLabels.accessibility(row, now: model.now))
        .accessibilityAction(named: "Open in Slack", onOpen)
        .accessibilityAction(named: "Mark addressed", onDone)
    }

    private var whereText: Text {
        let item = row.last
        switch row.kind {
        case .dm:
            return Text(row.isGroup ? "Group DM with you" : "Direct message to you")
        case .channel:
            return Text(RowLabels.channel(item)).font(Theme.mono(11)).foregroundStyle(Theme.ink)
        case .thread:
            return Text(RowLabels.channel(item)).font(Theme.mono(11)).foregroundStyle(Theme.ink)
                + Text(" › thread")
        }
    }

    /// The preview's runs, styled: mentions bold, inline code in mono on the panel tint.
    private var previewText: Text {
        var body = AttributedString()
        for run in preview.runs {
            var part = AttributedString(run.text)
            switch run {
            case .plain: break
            case .mention: part.font = Theme.ui(12.5, .bold)
            case .code:
                part.font = Theme.mono(11.5)
                part.backgroundColor = Theme.panel2
            }
            body += part
        }
        guard let prefix = RowLabels.previewPrefix(row, preview: preview) else { return Text(body) }
        return Text(prefix).fontWeight(.semibold) + Text(body)
    }

    /// Hover look plus the pointing hand. Push and pop stay paired, also when the row goes away
    /// under the pointer (Mark addressed).
    private func hover(_ inside: Bool) {
        guard inside != hovering else { return }
        hovering = inside
        if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
    }

    /// Arrival: the wash holds 2.5 s, then fades by 5 s; the "New" tag fades out at 4-5 s. Under
    /// Reduce Motion the presenter's deadline drops both (`washShown`).
    private func settle() {
        guard !reduceMotion, washOn || tagOn else { return }
        withAnimation(.easeInOut(duration: 2.5).delay(2.5)) { washOn = false }
        withAnimation(.easeOut(duration: 1).delay(4)) { tagOn = false }
    }

    /// Another arrival of a row already shown: light it again at once, then fade from there in
    /// the next update (set and faded in one update, SwiftUI would see no change).
    private func replay() {
        guard !reduceMotion else { return }
        var lit = Transaction()
        lit.disablesAnimations = true
        withTransaction(lit) {
            washOn = true
            tagOn = true
        }
        DispatchQueue.main.async { settle() }
    }
}

/// Type code chip: colour plus a two-letter code, so the key survives without colour vision.
struct Chip: View {
    let kind: DisplayKind

    var body: some View {
        Text(RowLabels.code(kind))
            .font(Theme.mono(9.5, .heavy))
            .kerning(0.3)
            .foregroundStyle(Theme.chipInk)
            .padding(.horizontal, 3)
            .frame(minWidth: 22, minHeight: 15)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.color(kind)))
            .fixedSize()
            .help(RowLabels.kindName(kind))
    }
}

private struct NewTag: View {
    var body: some View {
        Text("New")
            .font(Theme.ui(10, .bold))
            .foregroundStyle(Theme.badgeInk)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(Theme.badge))
            .fixedSize()
    }
}

/// Code from the message, kept readable: monospaced, no wrapping, two lines.
struct Snippet: View {
    let code: String

    var body: some View {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false).prefix(2).map(String.init)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line)
                    .font(Theme.mono(11))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(height: 16.5, alignment: .leading)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 7)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.panel2))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.rule, lineWidth: 1))
    }
}
