import AppKit
import ArgoCore
import SwiftUI

/// One row: a DM conversation or a mention. Two parts side by side: the message (photo | text),
/// where a click opens it in Slack, and the Mark addressed cell at the right edge, behind a
/// 1 pt line. Every line sits on the row's 4 pt grid (`Theme.rowInsets` and the line constants).
struct ItemRow: View {
    let row: DisplayRow
    let model: AppModel
    /// Parsed when the message reached the list (`AppModel.preview(for:)`), never here.
    let preview: MessagePreview
    let arrival: ListPresenter.Arrival?
    let isLast: Bool
    /// Publishes the message part's and the cell's bounds for the tips card's leader lines.
    let anchorsActions: Bool
    let onOpen: () -> Void
    let onDone: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false
    @ViewState private var messageSize: CGSize = .zero
    @GestureState private var pressing = false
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

    /// The message part's fill: the header colour while pressed, the hover colour under the pointer.
    private var messageFill: Color { pressing ? Theme.panel2 : hovering ? Theme.hover : Theme.panel }

    var body: some View {
        let name = RowLabels.name(row)
        let stale = !model.statusOK
        message(name: name)
            .padding(.trailing, Theme.cellWidth + 1)
            .overlay(alignment: .trailing) {
                HStack(spacing: 0) {
                    Theme.rule.frame(width: 1)
                    Button(action: onDone) {
                        Glyph.check
                            .stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                            .frame(width: 13, height: 13)
                    }
                    .buttonStyle(MarkCellStyle())
                    .tipAnchor(anchorsActions ? "done-cell" : nil)
                    .help("Mark addressed")
                    .accessibilityLabel("Mark addressed: \(name)")
                }
            }
            .opacity(stale ? 0.62 : 1)
            // The arrival wash covers the whole row, the cell included.
            .overlay {
                Theme.ink.opacity(washShown ? 0.09 : 0).allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                if !isLast { Rule() }
            }
            .onAppear(perform: settle)
            .onDisappear { hovering = false }
            .onChange(of: arrival?.generation) { _, generation in
                if generation != nil { replay() }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(RowLabels.accessibility(row, now: model.now))
            .accessibilityAction(.default, onOpen)
            .accessibilityAction(named: "Open in Slack", onOpen)
            .accessibilityAction(named: "Mark addressed", onDone)
    }

    /// The photo and the text. A click anywhere here (photo, names, chip, preview, empty space)
    /// opens the row in Slack; a press released outside it opens nothing. Not a button, so Tab
    /// passes it by.
    private func message(name: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            RowAvatar(row: row, model: model, ring: messageFill)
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
                .frame(height: Theme.nameLine)
                HStack(alignment: .center, spacing: 6) {
                    Chip(kind: row.kind, height: Theme.detailsLine)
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
                .frame(height: Theme.detailsLine)
                .padding(.top, Theme.lineGap)
                if !preview.isEmpty {
                    previewText
                        .font(Theme.ui(Theme.previewFontSize))
                        .lineSpacing(Theme.previewLeading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, Theme.previewLeading / 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, Theme.previewGap)
                }
                if let code = preview.snippet {
                    Snippet(code: code)
                        .padding(.top, Theme.previewGap)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.rowInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(messageFill)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { messageSize = $0 }
        .gesture(DragGesture(minimumDistance: 0)
            .updating($pressing) { _, pressing, _ in pressing = true }
            .onEnded { value in
                if CGRect(origin: .zero, size: messageSize).contains(value.location) { onOpen() }
            })
        .onHover { hovering = $0 }
        .tipAnchor(anchorsActions ? "open-row" : nil)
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
    var height: CGFloat = 15

    var body: some View {
        Text(RowLabels.code(kind))
            .font(Theme.mono(9.5, .heavy))
            .kerning(0.3)
            .foregroundStyle(Theme.chipInk)
            .padding(.horizontal, 3)
            .frame(minWidth: 22, minHeight: height)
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

/// Code from the message, kept readable: monospaced, no wrapping, two 16 pt lines, inset 4 pt
/// at the top and bottom and 8 pt at the sides, its line included.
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
                    .frame(height: 16, alignment: .leading)
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 7)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.panel2))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.rule, lineWidth: 1))
    }
}

/// The Mark addressed cell: the row's full height, 40 pt wide, its check centred on the name
/// line's middle. Under the pointer it lights in the tile colour; pressed, it turns white with a
/// green check.
struct MarkCellStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        @ViewState private var hovering = false

        var body: some View {
            let fill: Color = configuration.isPressed ? Theme.ink : hovering ? Theme.tile : .clear
            configuration.label
                .foregroundStyle(configuration.isPressed ? Theme.panel : Theme.ink)
                .frame(height: Theme.nameLine)
                .padding(.top, Theme.rowInsets.top)
                .frame(width: Theme.cellWidth)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(fill)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
