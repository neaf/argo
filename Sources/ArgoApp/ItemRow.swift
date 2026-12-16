import ArgoCore
import SwiftUI

/// One message waiting to be addressed (prototype `.item`).
struct ItemRow: View {
    let item: Item
    let now: Date
    let isLast: Bool
    let isFocused: Bool
    let onOpen: () -> Void
    let onDone: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false
    @ViewState private var washOn: Bool
    @ViewState private var barOn: Bool
    private let parsed: SlackText.Parsed

    init(item: Item, now: Date, fresh: Bool, isLast: Bool, isFocused: Bool,
         onOpen: @escaping () -> Void, onDone: @escaping () -> Void) {
        self.item = item
        self.now = now
        self.isLast = isLast
        self.isFocused = isFocused
        self.onOpen = onOpen
        self.onDone = onDone
        self.parsed = SlackText.parse(item.text)
        _washOn = State(initialValue: fresh)
        _barOn = State(initialValue: fresh)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            KindBadge(kind: item.kind)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.authorName)
                        .font(Theme.serif(14.5))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(ItemLabels.relative(item.date, now: now))
                        .font(Theme.ui(11.5))
                        .monospacedDigit()
                        .foregroundStyle(Theme.faint)
                        .help(ItemLabels.clock(item.date))
                }
                Text(ItemLabels.whereText(item))
                    .font(Theme.ui(11.5))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .padding(.top, 1)
                if !parsed.preview.characters.isEmpty {
                    Text(parsed.preview)
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.body)
                        .lineSpacing(2.5)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                if let code = parsed.code {
                    Snippet(code: code)
                        .padding(.top, 6)
                }
            }
        }
        .padding(EdgeInsets(top: 10, leading: 11, bottom: 11, trailing: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                Color.white.opacity(hovering || isFocused ? 0.55 : 0)
                Theme.goldSoft.opacity(washOn ? 1 : 0)
            }
        }
        .overlay(alignment: .leading) {
            Theme.gold.frame(width: 2).opacity(barOn ? 1 : 0)
        }
        .overlay(alignment: .bottom) {
            if !isLast { Theme.line.frame(height: 1) }
        }
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Theme.peacock, lineWidth: 2)
                    .padding(1)
            }
        }
        .overlay(alignment: .topTrailing) {
            if hovering || isFocused {
                RowActions(onOpen: onOpen, onDone: onDone)
                    .padding(.top, 7)
                    .padding(.trailing, 8)
                    .transition(.opacity.animation(.easeOut(duration: 0.12)))
            }
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .onAppear(perform: settle)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(ItemLabels.kindName(item.kind)) from \(item.authorName), \(ItemLabels.relative(item.date, now: now))")
        .accessibilityAction(named: "Open in Slack", onOpen)
        .accessibilityAction(named: "Mark addressed", onDone)
    }

    /// New arrival: the gold wash fades over ~4 s, the gold edge holds then fades by ~6 s.
    private func settle() {
        guard washOn || barOn else { return }
        if reduceMotion {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { washOn = false; barOn = false }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            withAnimation(.easeInOut(duration: 4)) { washOn = false }
        }
        withAnimation(.easeInOut(duration: 2.4).delay(3.6)) { barOn = false }
    }
}

struct KindBadge: View {
    let kind: ItemKind

    var body: some View {
        let wide = kind == .groupDM
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Theme.peacockSoft)
            .frame(width: 22, height: 22)
            .overlay {
                Glyph.kind(kind)
                    .stroke(Theme.peacock, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                    .frame(width: wide ? 14 : 13, height: 13)
            }
            .help(ItemLabels.kindName(kind))
    }
}

/// Code from the message, kept readable: monospaced, no wrapping, two lines, fading right edge.
struct Snippet: View {
    let code: String

    var body: some View {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false).prefix(2).map(String.init)
        VStack(alignment: .leading, spacing: 3.5) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line)
                    .font(Theme.mono(11.5))
                    .foregroundStyle(Theme.body)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.ink.opacity(0.06)))
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.85),
                                     .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
    }
}

private struct RowActions: View {
    let onOpen: () -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onOpen) {
                label(Glyph.open, "Open", size: 11, color: Theme.ink, weight: .regular)
            }
            .buttonStyle(HoverButtonStyle(radius: 6))
            .help("Open in Slack (Return)")

            Button(action: onDone) {
                label(Glyph.check, "Addressed", size: 12, color: Theme.peacock, weight: .semibold)
            }
            .buttonStyle(HoverButtonStyle(radius: 6, hoverFill: Theme.peacockSoft))
            .help("Mark addressed (E or Delete)")
        }
        .padding(2)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.surface)
                .shadow(color: Color(hex: 0x0C181E).opacity(0.12), radius: 1.5, y: 1)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(hex: 0x0C181E).opacity(0.12), lineWidth: 0.5)
        }
    }

    private func label(_ icon: VectorIcon, _ title: String, size: CGFloat, color: Color, weight: Font.Weight) -> some View {
        HStack(spacing: 5) {
            icon.stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: size, height: size)
            Text(title).font(Theme.ui(12, weight)).foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
    }
}
