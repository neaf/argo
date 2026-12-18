import AppKit
import ArgoCore
import SwiftUI

/// The setup card inside the floating window, from the first open to the result step. One MCP
/// gateway only. It draws `setup`; actions go to the running flow (none in offscreen renders).
struct SetupCard: View {
    let model: AppModel
    let setup: SetupFlow.Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(14)
        .frame(width: Theme.width, alignment: .leading)
    }

    private var flow: SetupFlow? { model.setupFlow }

    /// The running flow's approval wait (the app's default in offscreen renders).
    private var approvalWait: String {
        let wait = flow?.approvalTimeout ?? SetupFlow.defaultApprovalTimeout
        return Self.wait(seconds: Double(wait.components.seconds))
    }

    /// "5 minutes", "1 minute" or "90 seconds": the timeouts as the card names them.
    static func wait(seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s >= 60, s % 60 == 0 { return s == 60 ? "1 minute" : "\(s / 60) minutes" }
        return s == 1 ? "1 second" : "\(s) seconds"
    }

    @ViewBuilder private var content: some View {
        switch setup.stage {
        case .connect: connect
        case .checking:
            Title("Checking the gateway")
            Para(Text(setup.host).fontWeight(.bold).foregroundColor(Theme.ink))
            ProgressList(rows: setup.progress)
            Actions { Button("Cancel", action: model.setupCancel).buttonStyle(OutlineButtonStyle()) }
        case .browser:
            Title("Finish signing in in your browser")
            Para(Text("Your browser shows the sign-in page of ") + Text(setup.host).fontWeight(.bold).foregroundColor(Theme.ink)
                 + Text(". Come back here when it says you can close it."))
            ProgressList(rows: setup.progress)
            Actions {
                Button("Cancel", action: model.setupCancel).buttonStyle(OutlineButtonStyle())
                Button("Open again") { flow?.openAgain() }.buttonStyle(OutlineButtonStyle())
            }
        case .saving, .slack:
            Title("Connecting to Slack")
            Para(Text("Signed in to ") + Text(setup.host).fontWeight(.bold).foregroundColor(Theme.ink) + Text("."))
            if LoginStorage.kind == .keychain { KeychainNote() }  // dev builds keep the login in a file: no prompt
            ProgressList(rows: setup.progress)
            Actions { Button("Cancel", action: model.setupCancel).buttonStyle(OutlineButtonStyle()) }
        case .approval:
            Title("One more page in your browser")
            Para(Text("Slack asks whether your company's gateway may use Slack for you. Allow it there: that is what lets Argo see your mentions and DMs. Argo only ever reads, whatever the page lists. It checks again every few seconds."))
            ProgressList(rows: setup.progress)
            Actions {
                Button("Cancel", action: model.setupCancel).buttonStyle(OutlineButtonStyle())
                Button("Open again") { flow?.openAgain() }.buttonStyle(OutlineButtonStyle())
            }
        case .timedOut:
            Title("Sign-in timed out")
            Para(Text("Argo got no answer from the browser in \(Self.wait(seconds: OAuthClient.signInTimeout)). If you closed the sign-in page, open it again."))
            ProgressList(rows: setup.progress)
            Actions {
                Button("Change connection") { flow?.changeConnection() }.buttonStyle(OutlineButtonStyle())
                Button("Sign in to Slack") { flow?.openAgain() }.buttonStyle(PrimaryButtonStyle())
            }
        case .approvalTimedOut:
            Title("Slack's approval took too long")
            Para(Text("You are still signed in to ") + Text(setup.host).fontWeight(.bold).foregroundColor(Theme.ink)
                 + Text(". Argo stopped checking after \(approvalWait). If you allowed Slack in the browser, check again."))
            ProgressList(rows: setup.progress)
            Actions {
                Button("Change connection") { flow?.changeConnection() }.buttonStyle(OutlineButtonStyle())
                Button("Check again") { flow?.checkAgain() }.buttonStyle(PrimaryButtonStyle())
            }
        case .noSlack:
            Title("This gateway has no Slack")
            Para(Text("You are signed in to ") + Text(setup.host).fontWeight(.bold).foregroundColor(Theme.ink)
                 + Text(", but it offers no Slack server."))
            Para(Text("Argo can't read Slack here. Ask the team that runs your gateway to add Slack."))
            Actions {
                Button("Change connection") { flow?.changeConnection() }.buttonStyle(OutlineButtonStyle())
                Button("Check again") { flow?.checkAgain() }.buttonStyle(PrimaryButtonStyle())
            }
        case .confirmNewList(let count, let oldHost):
            ConfirmNewList(model: model, count: count, oldHost: oldHost, newHost: setup.host)
        case .found: FoundStep(model: model, setup: setup)
        }
    }

    @ViewBuilder private var connect: some View {
        if setup.isChange {
            Title("Change connection")
            Para(Text("Your list stays until the new sign-in works."))
        } else {
            Title("Argo keeps a list of what waits for you in Slack")
            Para(Text("Every mention and direct message to you stays on the list until you mark it addressed."))
        }
        Text("Your company's MCP gateway")
            .font(Theme.ui(12, .semibold))
            .padding(.top, 2)
        Text("Your company gives you one address for its MCP tools. Paste it here.")
            .font(Theme.ui(11.5))
            .foregroundStyle(Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
        if !setup.suggestions.isEmpty {
            FoundInClaude(urls: setup.suggestions) { flow?.use($0) }
                .padding(.top, 8)
        }
        AddressField(model: model, setup: setup)
            .padding(.top, 8)
        WhereToFind()
            .padding(.top, 7)
        if let problem = setup.problem {
            SetupAlert(problem: problem)
        }
        Promise()
        Actions {
            if setup.isChange {
                Button("Cancel", action: model.setupCancel).buttonStyle(OutlineButtonStyle())
            }
            Button("Sign in to Slack") { flow?.submit() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(setup.address.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }
}

/// The address field: a plain text field on the darker green, mono like an address.
struct AddressField: View {
    let model: AppModel
    let setup: SetupFlow.Snapshot
    @Environment(\.offscreen) private var offscreen

    static let placeholder = "https://mcp-gateway.example.com/mcp"

    var body: some View {
        let bad: Bool = switch setup.problem {
        case .invalid?, .message(.unreachable)?, .message(.notMCP)?: true
        default: false
        }
        Group {
            if offscreen {
                // `ImageRenderer` can't draw the AppKit-backed field: the same text, drawn
                // (docs/SwiftUI rendering.md "`ImageRenderer` skips AppKit-backed views").
                Text(setup.address.isEmpty ? Self.placeholder : setup.address)
                    .foregroundStyle(setup.address.isEmpty ? Theme.ink3 : Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("", text: Binding(get: { setup.address }, set: { model.setupFlow?.setAddress($0) }),
                          prompt: Text(Self.placeholder).foregroundStyle(Theme.ink3))
                    .textFieldStyle(.plain)
                    .foregroundStyle(Theme.ink)
                    .autocorrectionDisabled()
                    .onSubmit { model.setupFlow?.submit() }
                    .accessibilityLabel("Your company's MCP gateway address")
            }
        }
        .font(Theme.mono(11.5))
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.panel2))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
            .strokeBorder(bad ? Theme.bad : (setup.address.isEmpty ? Theme.ruleStrong : Theme.ink3), lineWidth: 1))
    }
}
