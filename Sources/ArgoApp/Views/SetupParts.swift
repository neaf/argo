import AppKit
import ArgoCore
import SwiftUI

/// The card's heading.
struct Title: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(Theme.ui(15, .bold))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 4)
    }
}

/// A paragraph of the card's text.
struct Para: View {
    let text: Text
    init(_ text: Text) { self.text = text }
    var body: some View {
        text
            .font(Theme.ui(12.5))
            .foregroundStyle(Theme.ink2)
            .lineSpacing(2.5)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 10)
    }
}

/// Buttons at the card's bottom right, with an optional note on the left.
struct Actions<Content: View>: View {
    var note: String?
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 8) {
            if let note {
                Text(note)
                    .font(Theme.ui(11.5))
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            content
        }
        .padding(.top, 14)
    }
}

/// Gateways found in Claude Code's config: one line each, host first, "Use" fills
/// the field and checks the address.
struct FoundInClaude: View {
    let urls: [URL]
    let use: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Found in Claude Code")
                .font(Theme.ui(11.5))
                .foregroundStyle(Theme.ink2)
                .padding(EdgeInsets(top: 6, leading: 10, bottom: 5, trailing: 10))
            ForEach(urls, id: \.self) { url in
                Rule()
                HStack(spacing: 8) {
                    (Text(url.host ?? url.absoluteString).fontWeight(.semibold).foregroundColor(Theme.ink)
                        + Text(path(url)).foregroundColor(Theme.ink3))
                        .font(Theme.mono(11.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Use") { use(url) }
                        .buttonStyle(OutlineButtonStyle())
                        .accessibilityLabel("Use \(url.host ?? url.absoluteString)")
                }
                .padding(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 6))
            }
        }
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.panel2))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.rule, lineWidth: 1))
    }

    private func path(_ url: URL) -> String {
        let p = url.path
        return p.isEmpty || p == "/" ? "" : p
    }
}

/// Under the field: where the address lives in Claude Code, with the command to copy, and in
/// Claude Desktop's connectors.
struct WhereToFind: View {
    static let command = "claude mcp list"
    @ViewState private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            note("Not sure? In Claude Code, run this command and copy your MCP gateway's https address. It often ends in /mcp.")
            Button(action: copy) {
                HStack(spacing: 8) {
                    Text(Self.command).font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.ink)
                    Text(copied ? "Copied" : "Copy").font(Theme.ui(11)).foregroundStyle(copied ? Theme.ok : Theme.ink3)
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.panel2))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.ruleStrong, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Copy the command")
            .accessibilityLabel("Copy the command \(Self.command)")
            note("In Claude Desktop, the address is in Settings, under Connectors.")
                .padding(.top, 2)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Theme.ui(11.5))
            .foregroundStyle(Theme.ink2)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.command, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
    }
}

/// What went wrong and the fix. Red text does not read on the green, so the lamp carries the
/// alarm.
struct SetupAlert: View {
    let problem: SetupFlow.Problem

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Lamp(ok: false, ring: false).padding(.top, 4)
            (Text(headline).fontWeight(.bold).foregroundColor(Theme.ink) + Text("\n") + Text(fix).foregroundColor(Theme.ink2))
                .font(Theme.ui(12))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.bannerBad))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.alertEdge, lineWidth: 1))
        .padding(.top, 10)
    }

    private var headline: String {
        switch problem {
        case .invalid: "This is not a web address."
        case .message(let message): message.text
        }
    }

    private var fix: String {
        switch problem {
        case .invalid: "Paste the full address, like \(AddressField.placeholder)."
        case .message(.unreachable), .message(.notMCP):
            "Check the address. The team that runs your MCP gateway can give you the right one."
        case .message: "Try again, or check the address."
        }
    }
}

/// The read-only promise under the field.
struct Promise: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            SetupGlyph.shield
                .stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                .frame(width: 13, height: 13)
                .padding(.top, 1)
            Text("Argo only reads Slack. It never sends, reacts or marks anything as read.")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Theme.ui(11.5))
        .foregroundStyle(Theme.ink2)
        .lineSpacing(2)
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.panel2))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.rule, lineWidth: 1))
        .padding(.top, 10)
    }
}

/// One line before macOS's keychain prompt, which Argo cannot word.
struct KeychainNote: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            SetupGlyph.shield
                .stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                .frame(width: 13, height: 13)
                .foregroundStyle(Theme.ink)
                .padding(.top, 2)
            (Text("macOS will ask to let Argo use its keychain item “Argo — Slack sign-in”. ")
                + Text("Argo keeps your gateway sign-in there. Choose ") + Text("Always Allow").fontWeight(.semibold).foregroundColor(Theme.ink)
                + Text("."))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Theme.ui(12))
        .foregroundStyle(Theme.ink2)
        .lineSpacing(2)
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.hover))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.ink3, lineWidth: 1))
        .padding(.bottom, 2)
    }
}

/// Each step done (green tick), running (spinner) or to come (ring).
struct ProgressList: View {
    let rows: [(mark: SetupFlow.Mark, text: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    icon(row.mark).frame(width: 16, height: 16)
                    Text(row.text)
                        .font(Theme.ui(12.5, row.mark == .now ? .semibold : .regular))
                        .foregroundStyle(row.mark == .todo ? Theme.ink2 : Theme.ink)
                }
            }
        }
        .padding(.top, 10)
    }

    @ViewBuilder private func icon(_ mark: SetupFlow.Mark) -> some View {
        switch mark {
        case .done:
            Glyph.check
                .stroke(Theme.ok, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 12, height: 12)
        case .now: Spinner()
        case .todo:
            Circle().strokeBorder(Theme.ink3, lineWidth: 1.5).frame(width: 8, height: 8)
        }
    }
}

/// A ring with a light quarter, turning once a second (still when motion is reduced).
private struct Spinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var turning = false

    var body: some View {
        ZStack {
            Circle().stroke(Theme.ruleStrong, lineWidth: 2)
            Circle().trim(from: 0, to: 0.25).stroke(Theme.ink, style: StrokeStyle(lineWidth: 2, lineCap: .butt))
        }
        .frame(width: 10, height: 10)
        .rotationEffect(.degrees(turning ? 360 : 0))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { turning = true }
        }
    }
}

/// The confirm step of a connection that starts a new list while the current one has rows
/// waiting. The old list is not deleted: its file is set aside next to the new one
/// (docs/Data files.md "State").
struct ConfirmNewList: View {
    let model: AppModel
    let count: Int
    let oldHost: String
    let newHost: String

    var body: some View {
        Title("Start a new list?")
        Para(Text("Your list from ") + Text(oldHost).fontWeight(.bold).foregroundColor(Theme.ink)
             + Text(" has \(count) \(count == 1 ? "item" : "items") waiting. ")
             + Text(newHost).fontWeight(.bold).foregroundColor(Theme.ink)
             + Text(" starts a new list; Argo keeps the old one in a file and stops showing it."))
        Actions {
            Button("Cancel", action: model.setupCancel).buttonStyle(OutlineButtonStyle())
            Button("Start new list") { model.setupFlow?.confirmNewList() }.buttonStyle(PrimaryButtonStyle())
        }
    }
}

/// The result step: who is signed in, what the 24-hour look-back found, Launch at Login.
struct FoundStep: View {
    let model: AppModel
    let setup: SetupFlow.Snapshot

    var body: some View {
        Title(setup.signedInAs.map { "Signed in as \($0)" } ?? "Signed in")
        Para(Text("Through ") + Text(setup.host).fontWeight(.bold).foregroundColor(Theme.ink) + Text("."))
        Text(model.lookingBack ? "Looking back 24 hours…" : "Waiting for you from the last 24 hours")
            .font(Theme.ui(12, .semibold))
        HStack(spacing: 0) {
            cell(.dm, "conversations")
            Theme.rule.frame(width: 1)
            cell(.channel, "mentions")
            Theme.rule.frame(width: 1)
            cell(.thread, "in threads")
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.panel2)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.rule, lineWidth: 1))
        .padding(.top, 10)
        .padding(.bottom, 4)
        if let error = model.errorText {
            Text(error)
                .font(Theme.ui(11.5))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        CheckBox(on: model.launchAtLoginChoice, label: "Launch at Login") {
            model.launchAtLoginChoice.toggle()
        }
        .padding(.top, 8)
        Actions { Button("Next", action: model.setupNext).buttonStyle(PrimaryButtonStyle()) }
    }

    private func cell(_ kind: DisplayKind, _ label: String) -> some View {
        let n = model.rows.filter { $0.kind == kind }.count
        return VStack(alignment: .leading, spacing: 3) {
            Group {
                if model.lookingBack { PulsingDash() } else { Text("\(n)") }
            }
            .font(Theme.mono(20, .bold))
            .monospacedDigit()
            HStack(spacing: 5) {
                Chip(kind: kind)
                Text(label).font(Theme.ui(11)).foregroundStyle(Theme.ink2).lineLimit(1).fixedSize()
            }
        }
        .padding(EdgeInsets(top: 7, leading: 9, bottom: 8, trailing: 2))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The count's placeholder while Argo looks back: a dash that breathes slowly (1.6 s), so the
/// screen shows it is still working. Still when the system asks for reduced motion.
private struct PulsingDash: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            Text("–").opacity(0.6)
        } else {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Text("–").opacity(0.3 + 0.7 * (0.5 + 0.5 * cos(t * 2 * .pi / 1.6)))
            }
        }
    }
}

/// A white square with a dark tick, and its label; the whole line toggles.
private struct CheckBox: View {
    let on: Bool
    let label: String
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(on ? Theme.ink : .clear)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(on ? Theme.ink : Theme.ink3, lineWidth: 1.5)
                    if on {
                        Glyph.check
                            .stroke(Theme.panel, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .frame(width: 10, height: 10)
                    }
                }
                .frame(width: 14, height: 14)
                Text(label).font(Theme.ui(12.5))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The step strip at the card's foot: 1 Connect, 2 Sign in, 3 Check.
struct StepStrip: View {
    /// Index of the current step; 3 when all are done.
    let step: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(["Connect", "Sign in", "Check"].enumerated()), id: \.offset) { k, name in
                if k > 0 { Theme.rule.frame(width: 1) }
                HStack(spacing: 4) {
                    if k < step { Text("✓").foregroundStyle(Theme.ok).fontWeight(.bold) }
                    Text("\(k + 1) \(name)")
                        .fontWeight(k == step ? .bold : .regular)
                        .foregroundStyle(k <= step ? Theme.ink : Theme.ink2)
                }
                // 1 pt lower than even padding: optically centred, same height.
                .padding(EdgeInsets(top: 6, leading: 10, bottom: 5, trailing: 10))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(Theme.mono(11))
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.panel2)
        .overlay(alignment: .top) { Rule() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(step >= 3 ? "Setup done" : "Setup step \(step + 1) of 3")
    }
}

/// The white button (one per card).
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovering = false

        var body: some View {
            configuration.label
                .font(Theme.ui(12, .bold))
                .foregroundStyle(Theme.panel)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(configuration.isPressed ? Theme.ink2 : (hovering ? Theme.ink.opacity(0.92) : Theme.ink)))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

enum SetupGlyph {
    /// A shield with a tick: the read-only promise.
    static let shield = VectorIcon(viewBox: CGSize(width: 12, height: 12)) { p in
        p.move(to: pt(6, 1.2)); p.addLine(to: pt(10, 2.7)); p.addLine(to: pt(10, 5.7))
        p.addQuadCurve(to: pt(6, 10.8), control: pt(10, 9.6))
        p.addQuadCurve(to: pt(2, 5.7), control: pt(2, 9.6))
        p.addLine(to: pt(2, 2.7)); p.closeSubpath()
        p.move(to: pt(4.2, 6.1)); p.addLine(to: pt(5.5, 7.3)); p.addLine(to: pt(7.9, 4.8))
    }
}
