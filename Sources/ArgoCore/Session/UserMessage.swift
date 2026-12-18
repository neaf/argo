import Foundation

/// One plain sentence per kind of problem. Views show only `text`; raw errors and server bodies
/// never reach the UI (`argo-probe -v` prints those).
public enum UserMessage: Equatable, Sendable {
    case unreachable(host: String)
    case noSlack
    case signedOut
    case slackUnreachable
    case browserWaiting
    case signInFailed
    case signInTimedOut
    case consentNeeded
    case consentWaiting
    case saveFailed
    case loadFailed
    case newerVersion
    case unreadable
    case listReplaced
    /// Setup only: the address answered, but not as a gateway Argo can sign in to.
    case notMCP
    /// `connection.json` exists but cannot be read; setup opens with this line.
    case connectionUnreadable
    /// Setup found the connection but could not write `connection.json`.
    case connectionNotSaved

    public var text: String {
        switch self {
        case .unreachable(let host): "Can't reach \(host)."
        case .notMCP: "This address is not an MCP gateway."
        case .connectionUnreadable: "Argo can't read its saved connection."
        case .connectionNotSaved: "Argo can't save this connection."
        case .noSlack: "This gateway offers no Slack."
        case .signedOut: "Signed out of Slack."
        case .slackUnreachable: "Can't check Slack right now."
        case .browserWaiting: "Finish signing in in your browser."
        case .signInFailed: "The sign-in did not finish. Click Sign in to try again."
        case .signInTimedOut: "The sign-in page closed or took too long. Click Sign in to try again."
        case .consentNeeded: "Slack needs your approval: click Sign in."
        case .consentWaiting: "Approve Slack access in the browser; Argo checks again shortly."
        case .saveFailed: "Argo can't save its list; changes may be lost after a restart."
        case .loadFailed: "Argo can't read its saved list; changes stay in memory until Argo quits."
        case .newerVersion: "The saved list is from a newer Argo; it is left as it is and changes are not saved."
        case .unreadable: "Argo couldn't read its saved list and started a new one; the old file is kept next to it."
        case .listReplaced: "This is a different Slack account or gateway: Argo deleted the old list and started a new one."
        }
    }

    /// A failed check of Slack. Only a lost login, a missing Slack server and consent get their
    /// own sentence; every other failure (HTTP, JSON-RPC, a bare 401 from the token endpoint,
    /// an odd result) is "can't check Slack", and the poll backs off.
    public init(pollError error: Error, host: String) {
        switch error {
        case GatewayError.signedOut: self = .signedOut
        case SlackError.noSlackServer: self = .noSlack
        case SlackError.slackAuthorization: self = .consentNeeded
        case let error as URLError where Self.unreachableCodes.contains(error.code): self = .unreachable(host: host)
        default: self = .slackUnreachable
        }
    }

    /// A browser sign-in that ended without a login.
    public init(signInError error: Error, host: String) {
        switch error {
        case GatewayError.signInTimedOut: self = .signInTimedOut
        case let error as URLError where Self.unreachableCodes.contains(error.code): self = .unreachable(host: host)
        default: self = .signInFailed
        }
    }

    /// URL loading errors that mean the host did not answer at all.
    private static let unreachableCodes: Set<URLError.Code> = [
        .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet, .networkConnectionLost,
    ]
}
