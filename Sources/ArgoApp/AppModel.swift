import AppKit
import ArgoCore
import Observation
import SwiftUI

/// Header drag, in screen points from where the drag started (y up).
@MainActor struct PanelDrag {
    let begin: () -> Void
    let move: (CGSize) -> Void
    let end: () -> Void
}

/// UI state over a `ListSource` snapshot: rows, arrivals, the undo toast, collapse. No source
/// (before any connection exists) reads as an empty, signed-out list that offers no sign-in.
@MainActor @Observable
final class AppModel {
    struct Toast: Equatable {
        let id = UUID()
        let message: String
        let canUndo: Bool
    }

    /// How a row came in: new rows slide in, a conversation already listed updates in place.
    enum Fresh { case arriving, updated }

    /// Tips card: after setup (with the step strip), or reopened from the menu.
    enum Tips { case afterSetup, fromMenu }

    @ObservationIgnored private(set) var source: ListSource?
    /// The source's last snapshot; views read its parts through the properties below.
    @ObservationIgnored private var snapshot = SourceSnapshot()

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
    /// Applies the result step's Launch at Login choice (set by AppDelegate; nil in fake runs).
    @ObservationIgnored var applyLaunchAtLogin: ((Bool) -> Void)?

    private(set) var rows: [DisplayRow] = []
    private(set) var status: SourceStatus = .signedOut
    /// A problem with the saved list (shown in the banner while Slack may be fine).
    private(set) var problem: UserMessage?
    /// The signed-in person's Slack name, for the menu.
    private(set) var selfName: String?
    /// The source offers "Sign in" (signed out, a failed sign-in, Slack waiting for approval).
    private(set) var canSignIn = false
    /// The last successful check, kept for the status strip while signed out.
    private(set) var lastCheck: Date?
    private(set) var collapsed = false
    /// The user opened the empty window from the empty bar; it stays until collapsed.
    private(set) var openedEmpty = false
    private(set) var toast: Toast?
    /// The toast is fading out in its place; it is dropped after (the window keeps its height).
    private(set) var toastFading = false
    /// Rows still showing their arrival wash and "New" tag.
    private(set) var fresh: [DisplayRow.ID: Fresh] = [:]
    /// Arrivals the user has not had in view yet (for "1 new below").
    private(set) var unseen: [DisplayRow.ID] = []
    /// Bumped on each arrival; the Sightline mark plays its "sighted" animation.
    private(set) var sightToken = 0
    /// Bumped when the source changes, so photos that arrived on disk are picked up.
    private(set) var avatarToken = 0
    private(set) var now = Date()
    var maxListHeight: CGFloat = 540
    /// The list's last measured content height, kept while the window is folded (not observed).
    @ObservationIgnored var listContentHeight: CGFloat = 0
    /// Moves the panel when the header is dragged (set by AppDelegate; nil offscreen).
    @ObservationIgnored var panelDrag: PanelDrag?

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var lastAddressed: DisplayRow.ID?
    @ObservationIgnored private var restoring: DisplayRow.ID?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var clockTask: Task<Void, Never>?

    /// `setup` draws the setup card with no flow behind it (offscreen renders).
    init(source: ListSource?, setup: SetupFlow.Snapshot? = nil) {
        self.source = source
        self.setup = setup
        source?.onChange = { [weak self] in self?.sourceChanged() }
        sourceChanged()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.now = Date()
            }
        }
    }

    // MARK: Derived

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
    var undoPending: Bool { toast?.canUndo == true }
    /// Nothing waits: the window folds into its bar, dimmed.
    /// A problem with the saved list keeps the window open on its banner, as a Slack problem does.
    var quiet: Bool {
        rows.isEmpty && !undoPending && !openedEmpty && statusOK && problem == nil && setup == nil && tips == nil
    }
    var showsPill: Bool { collapsed || quiet }
    /// The folded bar is the dimmed empty bar: nothing to address and Slack in view.
    var showsEmptyBar: Bool { showsPill && rows.isEmpty && statusOK && problem == nil && setup == nil && tips == nil }
    /// The banner shows: Slack can't be seen, or the saved list has a problem.
    var showsBanner: Bool { !statusOK || problem != nil }
    /// A photo file, a drawn sample portrait (fake data) or initials.
    func photo(_ userId: String) -> Photo { snapshot.photo(for: userId) }

    // MARK: Source

    private func sourceChanged() {
        snapshot = source?.snapshot ?? SourceSnapshot()
        let incoming = snapshot.rows
        status = snapshot.status
        problem = snapshot.problem
        selfName = snapshot.selfName
        canSignIn = snapshot.canSignIn
        if let date = snapshot.lastCheck { lastCheck = date }
        let previous = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.last.id) })
        var arrived: [DisplayRow.ID: Fresh] = [:]
        if loaded {
            for row in incoming where row.id != restoring {
                if let last = previous[row.id] {
                    if last != row.last.id { arrived[row.id] = .updated }
                } else {
                    arrived[row.id] = .arriving
                }
            }
        }
        restoring = nil
        now = Date()
        avatarToken += 1

        if arrived.isEmpty {
            rows = incoming
        } else {
            withAnimation(motion(.arrival)) { rows = incoming }
            fresh.merge(arrived) { $1 }
            unseen.append(contentsOf: arrived.keys.filter { !unseen.contains($0) })
            sightToken += 1
            // From the empty bar: a window that was open when the list emptied opens again
            // (`collapsed` is still false); a folded one wakes as the folded bar.
            let ids = Array(arrived.keys)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5.2))
                for id in ids { self?.fresh[id] = nil }
            }
        }
        let ids = Set(rows.map(\.id))
        unseen.removeAll { !ids.contains($0) }
        loaded = true
    }

    // MARK: Actions

    func markAddressed(_ id: DisplayRow.ID) {
        guard let row = rows.first(where: { $0.id == id }) else { return }
        lastAddressed = id
        withAnimation(motion(.rowChange)) {
            source?.markAddressed(id)
            showToast("Marked addressed: \(RowLabels.name(row))", canUndo: true)
        }
    }

    func undo() {
        guard undoPending, let id = lastAddressed else { return }
        restoring = id
        lastAddressed = nil
        withAnimation(motion(.rowChange)) {
            source?.undoLastAddressed()
            let name = rows.first(where: { $0.id == id }).map(RowLabels.name) ?? "the message"
            showToast("Back in the list: \(name)", canUndo: false)
        }
    }

    func open(_ row: DisplayRow) {
        if !SlackLink.open(row.last, teamId: snapshot.teamId) {
            showToast("This message has no Slack link", canUndo: false)
        }
    }

    func signIn() { source?.signIn() }

    func signOut() { source?.signOut() }

    // MARK: Setup and tips

    /// Shows the list of another source (after setup or Change connection…).
    func use(_ newSource: ListSource?) {
        source?.onChange = nil
        source = newSource
        loaded = false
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
        collapsed = false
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
        applyLaunchAtLogin?(launchAtLoginChoice)
        manager?.finishSetup()
        tips = .afterSetup
    }

    func showTips() {
        guard setup == nil else { return }
        collapsed = false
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
    func collapse() {
        guard !collapsed else { return }
        collapsed = true
        openedEmpty = false
    }

    func expand() {
        collapsed = false
        openedEmpty = rows.isEmpty
    }

    func markSeen(_ ids: [DisplayRow.ID]) {
        guard !ids.isEmpty else { return }
        unseen.removeAll { ids.contains($0) }
    }

    private static let toastFade = 0.15

    private func showToast(_ message: String, canUndo: Bool) {
        toast = Toast(message: message, canUndo: canUndo)
        toastFading = false
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(canUndo ? 6 : 2.6))
            guard !Task.isCancelled, let self else { return }
            // Fade in its place over the rows, then drop it. It floats over the list and takes
            // no layout, so neither step changes the window's height.
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduce ? nil : .easeOut(duration: Self.toastFade)) { self.toastFading = true }
            if !reduce { try? await Task.sleep(for: .seconds(Self.toastFade)) }
            guard !Task.isCancelled else { return }
            self.toast = nil
            self.toastFading = false
        }
    }

    /// The SwiftUI animation for a change that can resize the window, or nil with Reduce Motion.
    /// It is kept as `heightMotion`, so the list's height and the panel follow the same curve.
    private func motion(_ m: Motion) -> Animation? {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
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

    // MARK: Offscreen rendering

    func debugSet(toast message: String?, canUndo: Bool = true) {
        toast = message.map { Toast(message: $0, canUndo: canUndo) }
    }
    func debugSet(fresh: [DisplayRow.ID: Fresh], unseen: [DisplayRow.ID] = [], collapsed: Bool = false) {
        self.fresh = fresh
        self.unseen = unseen
        self.collapsed = collapsed
    }
    func debugSet(lastCheck date: Date) { lastCheck = date }
    func debugSet(tips: Tips?) { self.tips = tips }
}
