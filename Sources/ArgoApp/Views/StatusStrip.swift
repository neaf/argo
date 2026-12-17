import ArgoCore
import SwiftUI

/// The status strip: link state with its lamp, last check, oldest waiting. After a row action
/// the hint takes its place for a few seconds: the first two cells merge into the message, and
/// the last cell becomes Undo (empty when there is nothing to undo). The two cross-fade in
/// place; both are one line in the same type and padding, so the strip's size never changes
/// and nothing else moves.
struct StatusStrip: View {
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
            .padding(Theme.stripCellInsets)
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
    /// The rows come oldest first (`DisplayRow.rows`), so the first row is the oldest waiting.
    private var oldest: String {
        model.rows.first.map { RowLabels.age($0.oldest, now: model.now) } ?? "none"
    }
}

/// The status strip's last cell during the hint: "Undo ⌘Z", the whole cell the click target,
/// lit like a row on hover. ⌘Z itself is the panel's key equivalent.
private struct UndoCell: View {
    let undo: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: undo) {
            HStack(spacing: 6) {
                Text("Undo").fontWeight(.bold).foregroundStyle(Theme.ink)
                Text("⌘Z").foregroundStyle(Theme.ink3)
            }
            .padding(Theme.stripCellInsets)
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
