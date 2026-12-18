import AppKit
import ArgoCore
import Observation
import SwiftUI

/// Glue between the current `ListSource`, the setup flow and the views. Window behaviour lives in
/// the `ListPresenter` value; previews are parsed once per message (`PreviewCache`); one
/// scheduler task wakes the presenter at its next deadline and ages the rows every 30 s. No
/// source (before any connection exists) reads as an empty, signed-out list.
@MainActor @Observable
final class AppModel {
    /// Tips card: after setup (with the step strip), or reopened from the menu.
    enum Tips { case afterSetup, fromMenu }

    @ObservationIgnored private(set) var source: ListSource?
    /// Changes with every source switch, so the presenter drops the old list's state and an old
    /// hint cannot undo on the new list.
    @ObservationIgnored private var sourceId: Int
    /// The source's last snapshot; views read its parts through the properties below.
    private(set) var snapshot = SourceSnapshot()
    private(set) var presenter: ListPresenter
    @ObservationIgnored private var previews = PreviewCache()

    /// The setup card's state while setup runs (first open, or Change connection…).
    private(set) var setup: SetupFlow.Snapshot?
    /// The running setup's actions; nil in offscreen renders, which pass only a snapshot.
    @ObservationIgnored private(set) var setupFlow: SetupFlow?
    /// Ends or cancels setup (set by AppDelegate; nil offscreen).
    @ObservationIgnored var manager: ConnectionManager?
    private(set) var tips: Tips?
    /// The result step's Launch at Login box: ticked at first setup, the login item's state
    /// during Change connection.
    var launchAtLoginChoice = true
    /// The connection's host, for the menu.
    var connectionHost: String?
    /// Takes the result step's Launch at Login choice (set by AppDelegate; a fake run's item
    /// never registers the app; nil in renders).
    @ObservationIgnored var loginItem: LoginItem?

    /// Bumped when the source changes, so photos that arrived on disk are picked up.
    private(set) var avatarToken = 0
    /// The time the ages are drawn for; moves every 30 s and on every source change.
    private(set) var now = Date()
    var maxListHeight: CGFloat = 540
    /// The setup and tips cards scroll past this height, so they stay on screen.
    var maxCardHeight: CGFloat = .infinity
    /// The list's last measured content height, kept while the window is folded (not observed).
    @ObservationIgnored var listContentHeight = KeptListHeight()
    /// Moves the panel when the header is dragged (set by AppDelegate; nil offscreen).
    @ObservationIgnored var panelDrag: PanelDrag?

    @ObservationIgnored private var scheduler: Task<Void, Never>?
    @ObservationIgnored private var scheduledFor: Date?
    @ObservationIgnored private var nextAgeTick: Date

    private static let ageTick: TimeInterval = 30

    /// `setup` draws the setup card with no flow behind it, and `presenter` a window state built
    /// on `presenter.sourceId` (offscreen renders).
    init(source: ListSource?, setup: SetupFlow.Snapshot? = nil, tips: Tips? = nil,
         presenter: ListPresenter = ListPresenter()) {
        self.source = source
        self.setup = setup
        self.tips = tips
        self.presenter = presenter
        sourceId = presenter.sourceId ?? 0
        nextAgeTick = Date().addingTimeInterval(Self.ageTick)
        source?.onChange = { [weak self] in self?.sourceChanged() }
        sourceChanged()
    }

    // MARK: Derived

    var rows: [DisplayRow] { snapshot.rows }
    var status: SourceStatus { snapshot.status }
    /// A problem with the saved list (shown in the banner while Slack may be fine).
    var problem: UserMessage? { snapshot.problem }
    /// The signed-in person's Slack name, for the menu.
    var selfName: String? { snapshot.selfName }
    /// The source offers "Sign in" (signed out, a failed sign-in, Slack waiting for approval).
    var canSignIn: Bool { snapshot.canSignIn }
    /// The last successful check, kept for the status strip while signed out.
    var lastCheck: Date? { presenter.lastCheck }
    var hint: ListPresenter.Hint? { presenter.hint }

    var isSignedOut: Bool { status == .signedOut }
    /// The banner's sentence: what is wrong with Slack, else with the saved list.
    var errorText: String? {
        if case .error(let message) = status { return message.text }
        return problem?.text
    }
    var statusOK: Bool {
        if case .ok = status { return true }
        return false
    }
    /// One line for the menu: sign-in state, the error, or when Slack was last checked.
    var statusSummary: String {
        switch status {
        case .signedOut: return "Not signed in to Slack"
        case .error(let message): return message.text
        case .ok(let date) where date == .distantPast: return "Checking Slack…"
        case .ok(let date): return "Last checked Slack at \(date.formatted(date: .omitted, time: .shortened))"
        }
    }
    private var card: Bool { setup != nil || tips != nil }
    var showsPill: Bool { presenter.showsFoldedBar(card: card) }
    var showsEmptyBar: Bool { presenter.showsEmptyBar(card: card) }
    /// The banner shows: Slack can't be seen, or the saved list has a problem.
    var showsBanner: Bool { !statusOK || problem != nil }
    /// A photo file, a drawn sample portrait (fake data) or initials.
    func photo(_ userId: String) -> Photo { snapshot.photo(for: userId) }
    /// The row's preview, parsed when its message reached the list.
    func preview(for row: DisplayRow) -> MessagePreview { previews.preview(for: row.last) }

    // MARK: Source

    private func sourceChanged() {
        let next = source?.snapshot ?? SourceSnapshot()
        now = Date()
        previews.update(next.rows)
        var p = presenter
        let arrived = p.apply(next, sourceId: sourceId, now: now)
        avatarToken += 1
        if arrived {
            withAnimation(motion(.arrival)) { snapshot = next }
        } else {
            snapshot = next
        }
        presenter = p
        reschedule()
    }

    // MARK: Actions

    func markAddressed(_ id: DisplayRow.ID) {
        guard let row = rows.first(where: { $0.id == id }) else { return }
        withAnimation(motion(.rowChange)) {
            source?.markAddressed(id)
            presenter.addressed(row, now: Date())
        }
        reschedule()
    }

    /// From the hint's Undo or ⌘Z: only while the hint offers it, and only on the list it
    /// was addressed in.
    func undo() {
        var p = presenter
        guard p.undo(sourceId: sourceId, now: Date()) != nil else { return }
        // The hint and the row change in one update: undone alone, the hint would leave the
        // empty list quiet, and the window would fold into the empty bar for a frame.
        withAnimation(motion(.rowChange)) {
            presenter = p
            source?.undoLastAddressed()
        }
        reschedule()
    }

    func open(_ row: DisplayRow) {
        if !SlackOpener.open(row.last, teamId: snapshot.teamId) {
            presenter.notice("This message has no Slack link", now: Date())
            reschedule()
        }
    }

    func signIn() { source?.signIn() }

    func signOut() { source?.signOut() }

    // MARK: Setup and tips

    /// Shows the list of another source (after setup or Change connection…); the window's
    /// per-list state starts over.
    func use(_ newSource: ListSource?) {
        if newSource === source { return }
        source?.onChange = nil
        source = newSource
        sourceId += 1
        newSource?.onChange = { [weak self] in self?.sourceChanged() }
        sourceChanged()
    }

    /// `launchAtLogin` starts the result step's box.
    func beginSetup(_ flow: SetupFlow, launchAtLogin: Bool) {
        setupFlow = flow
        setup = flow.snapshot
        launchAtLoginChoice = launchAtLogin
        flow.onChange = { [weak self, weak flow] in
            guard let self, let flow, self.setupFlow === flow else { return }
            self.setup = flow.snapshot
        }
        tips = nil
        presenter.unfold()
    }

    /// Setup ended (the manager says so): the card goes.
    func endSetup() {
        setupFlow?.onChange = nil
        setupFlow = nil
        setup = nil
    }

    /// Cancel on the card: during Change connection back to the list as it was; at first setup
    /// back to the address.
    func setupCancel() { manager?.cancelSetup() }

    /// Next on the result step: Launch at Login as ticked, then the tips card.
    func setupNext() {
        loginItem?.set(launchAtLoginChoice)
        manager?.finishSetup()
        tips = .afterSetup
    }

    func showTips() {
        guard setup == nil else { return }
        presenter.unfold()
        tips = .fromMenu
    }

    /// "Show my list".
    func closeTips() { tips = nil }

    /// While the result step waits for the first look-back.
    var lookingBack: Bool {
        if case .ok(let date) = status { return date == .distantPast }
        return status == .signedOut
    }

    /// Folds the window up into its header bar, which stays in place (no fade: the header is
    /// the part that remains).
    func collapse() { presenter.fold() }

    func expand() { presenter.expand() }

    func markSeen(_ ids: [DisplayRow.ID]) {
        guard ids.contains(where: presenter.unseen.contains) else { return }
        presenter.markSeen(ids)
    }

    // MARK: Scheduler

    /// The one timer: sleeps to the presenter's next deadline or the next age tick, whichever
    /// comes first, and is replaced when that time changes.
    private func reschedule() {
        let deadline = min(presenter.nextDeadline ?? .distantFuture, nextAgeTick)
        if scheduler != nil, scheduledFor == deadline { return }
        scheduler?.cancel()
        scheduledFor = deadline
        scheduler = Task { [weak self] in
            // A few milliseconds late, so the wake never lands just before the deadline.
            let wait = deadline.timeIntervalSinceNow + 0.005
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            self?.fire()
        }
    }

    private func fire() {
        scheduler = nil
        let t = Date()
        if t >= nextAgeTick {
            now = t
            nextAgeTick = t.addingTimeInterval(Self.ageTick)
        }
        var p = presenter
        p.tick(now: t)
        if p != presenter { presenter = p }
        reschedule()
    }

    // MARK: Height motion

    /// The SwiftUI animation for a change that can resize the window, or nil with Reduce Motion.
    /// It is kept as `heightMotion`, so the list's height and the panel follow the same curve.
    private func motion(_ m: Motion) -> Animation? {
        guard !Motion.reduced else {
            heightMotion = nil
            return nil
        }
        heightMotion = (m, CACurrentMediaTime())
        return m.animation
    }

    /// The last animated change that can resize the window, and when it started.
    @ObservationIgnored private var heightMotion: (motion: Motion, start: CFTimeInterval)?

    /// The motion a height change measured now belongs to: one started in the last few frames
    /// (the list and the window measure their new height a frame or two after the change).
    var recentHeightMotion: Motion? {
        guard let (m, start) = heightMotion, CACurrentMediaTime() - start < 0.1 else { return nil }
        return m
    }
}
