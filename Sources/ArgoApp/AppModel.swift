import AppKit
import ArgoCore
import Observation
import SwiftUI

/// Sample photos drawn in the app for `--fake` (no network, no files).
@MainActor protocol SamplePortraits {
    func hasSamplePortrait(_ userId: String) -> Bool
}

/// Header drag, in screen points from where the drag started (y up).
@MainActor struct PanelDrag {
    let begin: () -> Void
    let move: (CGSize) -> Void
    let end: () -> Void
}

/// UI state over an `ItemSource`: rows, arrivals, the undo toast, collapse.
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

    @ObservationIgnored private(set) var source: ItemSource

    /// The setup card's state while setup runs (first open, or Change connection…).
    private(set) var setup: SetupFlow.Snapshot?
    @ObservationIgnored private(set) var setupFlow: SetupFlow?
    private(set) var tips: Tips?
    /// The result step's Launch at Login box, ticked by default (D-setup-3).
    var launchAtLoginChoice = true
    /// The connection's host, for the menu.
    var connectionHost: String?
    /// Applies the result step's Launch at Login choice (set by AppDelegate; nil in fake runs).
    @ObservationIgnored var applyLaunchAtLogin: ((Bool) -> Void)?
    /// Setup opened from the menu was cancelled: the list goes on as it was.
    @ObservationIgnored var onSetupCancelled: (() -> Void)?

    private(set) var rows: [DisplayRow] = []
    private(set) var status: SourceStatus
    /// The source offers "Sign in" (signed out, a failed sign-in, Slack waiting for approval).
    private(set) var canSignIn = false
    /// The last successful check, kept for the status strip while signed out.
    private(set) var lastCheck: Date?
    private(set) var collapsed = false
    /// The user opened the empty window from the quiet mark; it stays until collapsed.
    private(set) var openedEmpty = false
    private(set) var toast: Toast?
    /// The toast is fading out in its place; it leaves the layout (and the window shrinks) after.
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

    init(source: ItemSource) {
        self.source = source
        self.status = source.status
        source.onChange = { [weak self] in self?.sourceChanged() }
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
    var errorText: String? {
        if case .error(let text) = status { return text }
        return nil
    }
    var statusOK: Bool {
        if case .ok = status { return true }
        return false
    }
    /// One line for the menu: sign-in state, the error, or when Slack was last checked.
    var statusSummary: String {
        switch status {
        case .signedOut: return "Not signed in to Slack"
        case .error(let text): return text
        case .ok(let date) where date == .distantPast: return "Checking Slack…"
        case .ok(let date): return "Last checked Slack at \(date.formatted(date: .omitted, time: .shortened))"
        }
    }
    var undoPending: Bool { toast?.canUndo == true }
    /// Nothing waits: only the faint mark at the screen edge.
    var quiet: Bool { rows.isEmpty && !undoPending && !openedEmpty && statusOK && setup == nil && tips == nil }
    var showsPill: Bool { collapsed || quiet }
    /// The pill is the faint quiet mark (pinned at its right edge), not the collapsed header.
    var showsQuietMark: Bool { showsPill && rows.isEmpty && statusOK && setup == nil && tips == nil }
    /// A sample portrait instead of a photo file (fake mode only).
    func samplePortrait(_ userId: String) -> Bool {
        (source as? SamplePortraits)?.hasSamplePortrait(userId) ?? false
    }
    func avatarFile(_ userId: String) -> URL? { source.avatarFile(for: userId) }

    // MARK: Source

    private func sourceChanged() {
        let incoming = source.rows
        status = source.status
        canSignIn = source.canSignIn
        if case .ok(let date) = status, date != .distantPast { lastCheck = date }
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
        let wasEmpty = rows.isEmpty
        now = Date()
        avatarToken += 1

        if arrived.isEmpty {
            rows = incoming
        } else {
            withAnimation(motion(.arrival)) { rows = incoming }
            fresh.merge(arrived) { $1 }
            unseen.append(contentsOf: arrived.keys.filter { !unseen.contains($0) })
            sightToken += 1
            if wasEmpty { collapsed = false }  // the quiet mark opens into the window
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
            source.markAddressed(id)
            showToast("Marked addressed: \(RowLabels.name(row))", canUndo: true)
        }
    }

    func undo() {
        guard undoPending, let id = lastAddressed else { return }
        restoring = id
        lastAddressed = nil
        withAnimation(motion(.rowChange)) {
            source.undoLastAddressed()
            let name = rows.first(where: { $0.id == id }).map(RowLabels.name) ?? "the message"
            showToast("Back in the list: \(name)", canUndo: false)
        }
    }

    func open(_ row: DisplayRow) {
        if !SlackLink.open(row.last, teamId: source.slackTeamId) {
            showToast("This message has no Slack link", canUndo: false)
        }
    }

    func signIn() {
        Task { await source.signIn() }
    }

    func signOut() {
        Task { await source.signOut() }
    }

    // MARK: Setup and tips

    /// Shows the list of another source (after setup or Change connection…).
    func use(_ newSource: ItemSource) {
        source.onChange = nil
        source = newSource
        loaded = false
        newSource.onChange = { [weak self] in self?.sourceChanged() }
        sourceChanged()
    }

    func beginSetup(_ flow: SetupFlow) {
        setupFlow = flow
        setup = flow.snapshot
        flow.onChange = { [weak self, weak flow] in
            guard let self, let flow, self.setupFlow === flow else { return }
            self.setup = flow.snapshot
        }
        tips = nil
        collapsed = false
    }

    private func endSetup() {
        setupFlow?.onChange = nil
        setupFlow = nil
        setup = nil
    }

    /// Cancel on the card: back to the address; on the address of Change connection…, back to the list.
    func setupCancel() {
        guard let flow = setupFlow else { return }
        if flow.snapshot.stage == .connect, flow.snapshot.isChange {
            endSetup()
            onSetupCancelled?()
        } else {
            flow.cancel()
        }
    }

    /// Next on the result step: Launch at Login as ticked, then the tips card.
    func setupNext() {
        applyLaunchAtLogin?(launchAtLoginChoice)
        endSetup()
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
            // Fade first, in its place in the footer; then the window's height glides back
            // with nothing left to draw, so the footer stays one block (user, 2026-12-17).
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduce ? nil : .easeOut(duration: Self.toastFade)) { self.toastFading = true }
            if !reduce { try? await Task.sleep(for: .seconds(Self.toastFade)) }
            guard !Task.isCancelled else { return }
            withAnimation(self.motion(.toastOut)) {
                self.toast = nil
                self.toastFading = false
            }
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
