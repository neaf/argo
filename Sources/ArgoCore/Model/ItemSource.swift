import Foundation

public enum SourceStatus: Equatable, Sendable { case ok(lastCheck: Date), signedOut, error(String) }

@MainActor public protocol ItemSource: AnyObject {
    /// What waits: one row per DM conversation or mention, oldest waiting first.
    var rows: [DisplayRow] { get }
    var status: SourceStatus { get }
    /// Marks a whole row addressed: a DM conversation up to its latest message, or one mention.
    func markAddressed(_ rowId: DisplayRow.ID)
    /// Restores the last row marked addressed (one level).
    func undoLastAddressed()
    func signIn() async
    /// Whether the UI offers "Sign in" now (signed out, a failed sign-in, Slack waiting for approval).
    var canSignIn: Bool { get }
    /// A downloaded profile photo for a Slack user id, if one is cached on disk.
    func avatarFile(for userId: String) -> URL?
    /// Slack team id for `slack://` links (`SlackDesktop`); nil opens the https permalink.
    var slackTeamId: String? { get }
    var onChange: (() -> Void)? { get set }
    /// The signed-in person's Slack name, for the menu (nil until known).
    var selfName: String? { get }
    /// Removes the login; the browser does not open by itself afterwards.
    func signOut() async
}

public extension ItemSource {
    var canSignIn: Bool { status == .signedOut }
    func avatarFile(for userId: String) -> URL? { nil }
    var slackTeamId: String? { nil }
    var selfName: String? { nil }
    func signOut() async {}
}
