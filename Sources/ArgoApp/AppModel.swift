import AppKit
import ArgoCore
import Observation
import SwiftUI

/// UI state over an `ItemSource`: sorted items, arrivals, the undo toast, collapse.
@MainActor @Observable
final class AppModel {
    enum Order: String { case oldestFirst, newestFirst }

    struct Toast: Equatable {
        let id = UUID()
        let message: String
        let canUndo: Bool
    }

    @ObservationIgnored let source: ItemSource

    private(set) var items: [Item] = []
    private(set) var status: SourceStatus
    /// The source offers "Sign in" (signed out, a failed sign-in, Slack waiting for approval).
    private(set) var canSignIn = false
    var order: Order {
        didSet {
            UserDefaults.standard.set(order.rawValue, forKey: "order")
            withAnimation(motion(.easeInOut(duration: 0.25))) { items = sorted(items) }
        }
    }
    private(set) var collapsed = false
    private(set) var shrinking = false
    /// The user opened the empty window from the quiet mark; it stays until collapsed.
    private(set) var openedEmpty = false
    private(set) var toast: Toast?
    /// Arrivals still showing their gold wash.
    private(set) var fresh: Set<Item.ID> = []
    /// Arrivals the user has not had in view yet (for "1 new below").
    private(set) var unseen: [Item.ID] = []
    /// Bumped on each arrival; the Sightline mark plays its "sighted" animation.
    private(set) var sightToken = 0
    private(set) var now = Date()
    var maxListHeight: CGFloat = 560

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var lastAddressed: Item.ID?
    @ObservationIgnored private var restoring: Item.ID?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var clockTask: Task<Void, Never>?

    init(source: ItemSource) {
        self.source = source
        self.status = source.status
        self.order = Order(rawValue: UserDefaults.standard.string(forKey: "order") ?? "") ?? .oldestFirst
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
    var quiet: Bool { items.isEmpty && !undoPending && !openedEmpty && statusOK }
    var showsPill: Bool { collapsed || quiet }

    // MARK: Source

    private func sourceChanged() {
        let incoming = source.items
        status = source.status
        canSignIn = source.canSignIn
        let known = Set(items.map(\.id))
        let arrived = loaded ? incoming.map(\.id).filter { !known.contains($0) && $0 != restoring } : []
        restoring = nil
        let wasEmpty = items.isEmpty
        now = Date()

        if arrived.isEmpty {
            items = sorted(incoming)
        } else {
            withAnimation(motion(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.45))) {
                items = sorted(incoming)
            }
            fresh.formUnion(arrived)
            unseen.append(contentsOf: arrived)
            sightToken += 1
            if wasEmpty { collapsed = false }  // the quiet mark opens into the window
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(6.5))
                self?.fresh.subtract(arrived)
            }
        }
        let ids = Set(items.map(\.id))
        unseen.removeAll { !ids.contains($0) }
        loaded = true
    }

    private func sorted(_ list: [Item]) -> [Item] {
        list.sorted { a, b in
            if a.date != b.date { return order == .oldestFirst ? a.date < b.date : a.date > b.date }
            return order == .oldestFirst ? a.ts < b.ts : a.ts > b.ts
        }
    }

    // MARK: Actions

    func markAddressed(_ id: Item.ID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        lastAddressed = id
        withAnimation(motion(.easeOut(duration: 0.24))) {
            source.markAddressed(id)
            showToast("Marked addressed: \(item.authorName)", canUndo: true)
        }
    }

    func undo() {
        guard undoPending, let id = lastAddressed else { return }
        restoring = id
        lastAddressed = nil
        withAnimation(motion(.easeOut(duration: 0.24))) {
            source.undoLastAddressed()
            showToast("Back in the list", canUndo: false)
        }
    }

    func open(_ item: Item) {
        if !SlackLink.open(item) {
            showToast("This message has no Slack link", canUndo: false)
        }
    }

    func signIn() {
        Task { await source.signIn() }
    }

    func toggleOrder() {
        order = order == .oldestFirst ? .newestFirst : .oldestFirst
    }

    func collapse() {
        guard !collapsed else { return }
        withAnimation(motion(.easeIn(duration: 0.18))) { shrinking = true }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.18))
            guard let self else { return }
            self.collapsed = true
            self.openedEmpty = false
            self.shrinking = false
        }
    }

    func expand() {
        collapsed = false
        openedEmpty = items.isEmpty
    }

    func markSeen(_ ids: [Item.ID]) {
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
    func debugSet(fresh ids: [Item.ID], unseen: [Item.ID] = [], collapsed: Bool = false) {
        fresh = Set(ids)
        self.unseen = unseen
        self.collapsed = collapsed
    }
}
