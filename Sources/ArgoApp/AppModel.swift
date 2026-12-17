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

    @ObservationIgnored let source: ItemSource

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
    var quiet: Bool { rows.isEmpty && !undoPending && !openedEmpty && statusOK }
    var showsPill: Bool { collapsed || quiet }
    /// The pill is the faint quiet mark (pinned at its right edge), not the collapsed header.
    var showsQuietMark: Bool { showsPill && rows.isEmpty && statusOK }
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
            withAnimation(motion(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.35))) { rows = incoming }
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
        withAnimation(motion(.easeOut(duration: 0.22))) {
            source.markAddressed(id)
            showToast("Marked addressed: \(RowLabels.name(row))", canUndo: true)
        }
    }

    func undo() {
        guard undoPending, let id = lastAddressed else { return }
        restoring = id
        lastAddressed = nil
        withAnimation(motion(.easeOut(duration: 0.22))) {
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

    private func showToast(_ message: String, canUndo: Bool) {
        toast = Toast(message: message, canUndo: canUndo)
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(canUndo ? 6 : 2.6))
            guard !Task.isCancelled, let self else { return }
            withAnimation(self.motion(.easeOut(duration: 0.2))) { self.toast = nil }
        }
    }

    private func motion(_ animation: Animation) -> Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation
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
}
