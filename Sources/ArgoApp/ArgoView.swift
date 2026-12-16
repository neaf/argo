import ArgoCore
import SwiftUI

/// Root of the floating panel: the window, or the count pill when collapsed / quiet.
/// Reports its size so the panel can hug it, docked at its top-right corner.
struct ArgoRoot: View {
    let model: AppModel
    var onSize: (CGSize) -> Void = { _ in }

    var body: some View {
        Group {
            if model.showsPill {
                PillView(model: model)
            } else {
                ArgoWindow(model: model)
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

struct ArgoWindow: View {
    let model: AppModel
    private let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    var body: some View {
        VStack(spacing: 0) {
            Header(model: model)
            Theme.line.frame(height: 1)
            if !model.statusOK {
                StatusLine(model: model)
                Theme.line.frame(height: 1)
            }
            if model.items.isEmpty {
                EmptyNote(signedOut: model.canSignIn)
            } else {
                ItemList(model: model)
            }
            if let toast = model.toast {
                VStack(spacing: 0) {
                    Theme.line.frame(height: 1)
                    ToastBar(toast: toast, undo: model.undo)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: Theme.width)
        .background(Frost(shape: shape, tint: 0.86))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(hex: 0x0C181E).opacity(0.28), lineWidth: 0.5))
        .scaleEffect(model.shrinking ? 0.92 : 1, anchor: .topTrailing)
        .opacity(model.shrinking ? 0 : 1)
    }
}

private struct Header: View {
    let model: AppModel

    var body: some View {
        let n = model.items.count
        HStack(spacing: 9) {
            Sightline(on: n > 0, size: 20, sightToken: model.sightToken)
            Text("Argo")
                .font(Theme.serif(16))
                .kerning(0.16)
                .foregroundStyle(Theme.ink)
            Group {
                if n > 0 {
                    Text("\(Text("\(n)").foregroundStyle(Theme.ink).fontWeight(.semibold)) to address")
                } else {
                    Text("Nothing to address")
                }
            }
            .font(Theme.ui(12.5))
            .monospacedDigit()
            .foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
            IconButton(icon: Glyph.order,
                       help: model.order == .oldestFirst
                           ? "Oldest first. Click to show newest first."
                           : "Newest first. Click to show oldest first.",
                       flipped: model.order == .newestFirst,
                       action: model.toggleOrder)
            IconButton(icon: Glyph.collapse, help: "Collapse", action: model.collapse)
        }
        .padding(EdgeInsets(top: 10, leading: 13, bottom: 9, trailing: 10))
    }
}

private struct IconButton: View {
    let icon: VectorIcon
    let help: String
    var flipped = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            IconLabel(icon: icon, flipped: flipped)
        }
        .buttonStyle(HoverButtonStyle(radius: 7))
        .help(help)
        .accessibilityLabel(help)
    }

    private struct IconLabel: View {
        let icon: VectorIcon
        let flipped: Bool
        @ViewState private var hovering = false

        var body: some View {
            icon.stroke(hovering ? Theme.ink : Theme.muted,
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: 14, height: 14)
                .scaleEffect(x: 1, y: flipped ? -1 : 1)
                .frame(width: 26, height: 26)
                .onHover { hovering = $0 }
        }
    }
}

/// Shown under the header when Argo cannot see Slack.
private struct StatusLine: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            SightlineGeometry.diamond
                .fill(Theme.gold)
                .frame(width: 10, height: 10)
            Text(message)
                .font(Theme.ui(12))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if model.canSignIn {
                Button("Sign in", action: model.signIn)
                    .buttonStyle(FilledButtonStyle())
            }
        }
        .padding(EdgeInsets(top: 8, leading: 13, bottom: 8, trailing: 10))
        .frame(minHeight: 40)
        .background(Color.white.opacity(0.45))
    }

    private var message: String {
        if model.isSignedOut { return "Not signed in to Slack" }
        return model.errorText ?? "Can't check Slack"  // LiveSource words its errors in full
    }
}

private struct EmptyNote: View {
    let signedOut: Bool

    var body: some View {
        VStack(spacing: 2) {
            Text(signedOut ? "Not watching yet" : "Nothing to address")
                .font(Theme.serif(15))
                .foregroundStyle(Theme.ink)
            Text(signedOut ? "Sign in to Slack and new mentions and direct messages will show up here."
                           : "New mentions and direct messages will show up here.")
                .font(Theme.ui(13))
                .foregroundStyle(Theme.muted)
                .lineSpacing(3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(EdgeInsets(top: 26, leading: 20, bottom: 28, trailing: 20))
        .frame(maxWidth: .infinity)
    }
}

private struct ToastBar: View {
    let toast: AppModel.Toast
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(toast.message)
                .font(Theme.ui(12.5))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
            if toast.canUndo {
                Button("Undo", action: undo)
                    .buttonStyle(FilledButtonStyle())
                    .help("Undo (⌘Z)")
            }
        }
        .padding(EdgeInsets(top: 8, leading: 13, bottom: 8, trailing: 10))
        .frame(height: 40)
        .background(Color.white.opacity(0.6))
        .accessibilityElement(children: .contain)
    }
}

/// Collapsed: Sightline + count. Quiet (nothing waits): only a faint frame,
/// "Nothing to address" slides out on hover.
struct PillView: View {
    let model: AppModel
    @ViewState private var hovering = false

    var body: some View {
        let n = model.items.count
        let quiet = n == 0
        Button(action: model.expand) {
            HStack(spacing: 0) {
                Sightline(on: !quiet, size: quiet ? 14 : 18, sightToken: model.sightToken)
                if quiet {
                    if hovering {
                        Text("Nothing to address")
                            .font(Theme.ui(11.5, .medium))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.leading, 5)
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }
                } else {
                    Text("\(n)")
                        .font(Theme.ui(13, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink)
                        .padding(.leading, 6)
                    Text("to address")
                        .font(Theme.ui(12, .medium))
                        .foregroundStyle(Theme.muted)
                        .padding(.leading, 6)
                }
            }
            .padding(.leading, quiet ? 6 : 7)
            .padding(.trailing, quiet ? 6 : 11)
            .frame(height: quiet ? 20 : 28)
            .background(Frost(shape: Capsule(), tint: quiet ? 0.55 : 0.86))
            .overlay(Capsule().strokeBorder(Color(hex: 0x0C181E).opacity(quiet ? 0.2 : 0.25), lineWidth: 0.5))
            .contentShape(Capsule())
            .opacity(quiet ? (hovering ? 0.9 : 0.42) : 1)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.25)) { hovering = h } }
        .help(quiet ? "Nothing to address" : "Expand Argo")
        .accessibilityLabel(quiet ? "Argo: nothing to address. Expand" : "Argo: \(n) to address. Expand")
    }
}
