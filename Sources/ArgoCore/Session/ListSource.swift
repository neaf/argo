import Foundation

/// Whether Argo can see Slack. Problems with the saved list are not a status: they are
/// `SourceSnapshot.problem`, so the lamp and the last check stay true while Slack answers.
public enum SourceStatus: Equatable, Sendable {
    case ok(lastCheck: Date)
    case signedOut
    case error(UserMessage)
}

/// What a row's face shows for one Slack user.
public enum Photo: Equatable, Sendable {
    /// A downloaded profile photo on disk.
    case file(URL)
    /// A portrait drawn by the app (fake data only).
    case sample
    /// Initials.
    case none
}

/// Everything the UI reads from a list source, as one value.
public struct SourceSnapshot: Equatable, Sendable {
    /// What waits: one row per DM conversation or mention, oldest waiting first.
    public var rows: [DisplayRow]
    public var status: SourceStatus
    /// Whether the UI offers "Sign in" now (signed out, a failed sign-in, Slack waiting for approval).
    public var canSignIn: Bool
    /// The signed-in person's Slack name, for the menu (nil until known).
    public var selfName: String?
    /// Slack team id for `slack://` links (`SlackDesktop`); nil opens the https permalink.
    public var teamId: String?
    /// The last successful check of Slack; nil before the first one.
    public var lastCheck: Date?
    /// Faces by Slack user id; a missing id shows initials.
    public var photos: [String: Photo]
    /// A problem with the saved list, shown while Slack may still be fine.
    public var problem: UserMessage?

    public init(rows: [DisplayRow] = [], status: SourceStatus = .signedOut, canSignIn: Bool = false,
                selfName: String? = nil, teamId: String? = nil, lastCheck: Date? = nil,
                photos: [String: Photo] = [:], problem: UserMessage? = nil) {
        self.rows = rows
        self.status = status
        self.canSignIn = canSignIn
        self.selfName = selfName
        self.teamId = teamId
        self.lastCheck = lastCheck
        self.photos = photos
        self.problem = problem
    }

    public func photo(for userId: String) -> Photo { photos[userId] ?? .none }
}

/// The list the window shows: the live connection (`ConnectionSession`) or fake data. Every
/// change reaches the UI as a new `snapshot` after `onChange`; actions start their own work and
/// return at once.
@MainActor public protocol ListSource: AnyObject {
    var snapshot: SourceSnapshot { get }
    var onChange: (() -> Void)? { get set }
    /// Marks a whole row addressed: a DM conversation up to its latest message, or one mention.
    func markAddressed(_ rowId: DisplayRow.ID)
    /// Restores the last row marked addressed (one level).
    func undoLastAddressed()
    /// The user clicked Sign in.
    func signIn()
    /// Removes the login; the browser does not open by itself afterwards.
    func signOut()
}

/// A list `ConnectionManager` runs: the live `ConnectionSession`, or fake data.
@MainActor public protocol ManagedSession: ListSource {
    /// The gateway endpoint and, once known, the Slack user the list belongs to.
    var owner: ConnectionOwner { get }
    func start()
    /// For good: afterwards it never writes its file or calls back.
    func close() async
}
