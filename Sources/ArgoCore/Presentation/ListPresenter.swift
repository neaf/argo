import Foundation

/// The window's state over one list source, with time as an input: which rows just arrived,
/// which arrivals the user has not had in view, the hint after a row action, and whether the
/// window folds. A value: the app holds one and sleeps until `nextDeadline`.
public struct ListPresenter: Equatable, Sendable {
    public enum ArrivalKind: Equatable, Sendable {
        /// A row not in the list before: it slides in.
        case new
        /// A conversation already listed got another message.
        case updated
    }

    /// A row's arrival marks: the wash holds 2.5 s and fades by 5 s, the "New" tag fades out at
    /// 4-5 s. Each arrival keeps its own deadline, so a later arrival never cuts one short.
    public struct Arrival: Equatable, Sendable {
        public var kind: ArrivalKind
        /// Bumped by every arrival of this row; the row replays its wash and tag when it changes.
        public var generation: Int
        public var since: Date
        public var until: Date { since.addingTimeInterval(ListPresenter.arrivalTime) }
    }

    /// The row a hint can bring back, and the source it was addressed in.
    public struct UndoTarget: Equatable, Sendable {
        public var rowId: DisplayRow.ID
        public var name: String
        public var sourceId: Int
    }

    /// The status strip's message after a row action ("Marked addressed: <name>").
    public struct Hint: Equatable, Sendable {
        public var message: String
        /// Set while Undo is offered.
        public var undo: UndoTarget?
        /// When the hint starts to fade out.
        public var expires: Date
        /// Fading: the strip shows its readout again; the hint goes after `hintFade`.
        public var fading = false
    }

    public static let arrivalTime: TimeInterval = 5
    public static let undoHintTime: TimeInterval = 6
    public static let backHintTime: TimeInterval = 2.6
    public static let hintFade: TimeInterval = 0.15

    public private(set) var arrivals: [DisplayRow.ID: Arrival] = [:]
    /// Arrivals the user has not had in view yet (for "1 new below"), in arrival order.
    public private(set) var unseen: [DisplayRow.ID] = []
    public private(set) var hint: Hint?
    public private(set) var collapsed = false
    /// The user opened the empty window from the empty bar; it stays until folded.
    public private(set) var openedEmpty = false
    /// The last successful check, kept while the source reports none (signed out).
    public private(set) var lastCheck: Date?
    /// Bumped on each batch of arrivals; the Sightline mark plays its "sighted" animation.
    public private(set) var sightToken = 0
    /// The source the state belongs to; nil before the first snapshot.
    public private(set) var sourceId: Int?

    /// The last snapshot's rows (row id to the id of the message it shows) and what the fold
    /// rules read from it.
    private var shown: [DisplayRow.ID: Item.ID] = [:]
    private var statusOK = false
    private var hasProblem = false
    private var loaded = false
    /// The row an undo brings back: it returns without arrival marks.
    private var restoring: DisplayRow.ID?
    private var generation = 0

    public init() {}

    // MARK: Source

    /// Takes the source's new snapshot. Another source than before resets the per-list state
    /// first. Returns whether rows arrived (the app animates those).
    @discardableResult
    public mutating func apply(_ snapshot: SourceSnapshot, sourceId: Int, now: Date) -> Bool {
        if let current = self.sourceId, current != sourceId { reset() }
        self.sourceId = sourceId
        if case .ok = snapshot.status { statusOK = true } else { statusOK = false }
        hasProblem = snapshot.problem != nil
        if let date = snapshot.lastCheck { lastCheck = date }

        var arrived: [(DisplayRow.ID, ArrivalKind)] = []
        if loaded {
            for row in snapshot.rows where row.id != restoring {
                if let last = shown[row.id] {
                    if last != row.last.id { arrived.append((row.id, .updated)) }
                } else {
                    arrived.append((row.id, .new))
                }
            }
        }
        restoring = nil
        loaded = true
        shown = Dictionary(snapshot.rows.map { ($0.id, $0.last.id) }) { _, last in last }

        for (id, kind) in arrived {
            generation += 1
            arrivals[id] = Arrival(kind: kind, generation: generation, since: now)
            if !unseen.contains(id) { unseen.append(id) }
        }
        if !arrived.isEmpty { sightToken += 1 }
        arrivals = arrivals.filter { shown[$0.key] != nil }
        unseen.removeAll { shown[$0] == nil }
        tick(now: now)
        return !arrived.isEmpty
    }

    /// Drops the per-list state: hint and its undo, arrival and unseen marks, the last check and
    /// the opened-empty window. The fold stays as the user left it.
    public mutating func reset() {
        arrivals = [:]
        unseen = []
        hint = nil
        openedEmpty = false
        lastCheck = nil
        shown = [:]
        statusOK = false
        hasProblem = false
        loaded = false
        restoring = nil
    }

    // MARK: Row actions

    /// Call after the source marked `row` addressed: the hint offers Undo for 6 s.
    public mutating func addressed(_ row: DisplayRow, now: Date) {
        let name = RowLabels.name(row)
        hint = Hint(message: "Marked addressed: \(name)",
                    undo: UndoTarget(rowId: row.id, name: name, sourceId: sourceId ?? 0),
                    expires: now.addingTimeInterval(Self.undoHintTime))
    }

    /// Starts an undo when the hint offers one for `sourceId`; returns the row to bring back.
    /// The hint becomes "Back in the list" (2.6 s) and the row returns without arrival marks.
    public mutating func undo(sourceId: Int, now: Date) -> DisplayRow.ID? {
        guard let target = hint?.undo, target.sourceId == sourceId, self.sourceId == sourceId else { return nil }
        restoring = target.rowId
        hint = Hint(message: "Back in the list: \(target.name)", undo: nil,
                    expires: now.addingTimeInterval(Self.backHintTime))
        return target.rowId
    }

    /// A short message with nothing to undo (an action that could not run).
    public mutating func notice(_ message: String, now: Date) {
        hint = Hint(message: message, undo: nil, expires: now.addingTimeInterval(Self.backHintTime))
    }

    public var undoPending: Bool { hint?.undo != nil }

    // MARK: Fold

    public mutating func fold() {
        guard !collapsed else { return }
        collapsed = true
        openedEmpty = false
    }

    /// Opened by hand: an empty list stays open on its note until folded.
    public mutating func expand() {
        collapsed = false
        openedEmpty = shown.isEmpty
    }

    /// Shows the window for a card (setup, tips) without touching the empty note.
    public mutating func unfold() { collapsed = false }

    public mutating func markSeen(_ ids: [DisplayRow.ID]) {
        guard !ids.isEmpty else { return }
        unseen.removeAll { ids.contains($0) }
    }

    /// Nothing waits: the window folds by itself into its bar, dimmed. A problem with Slack or
    /// with the saved list keeps it open on its banner; so does a card (`card`: setup or tips).
    public func quiet(card: Bool) -> Bool {
        shown.isEmpty && !undoPending && !openedEmpty && statusOK && !hasProblem && !card
    }

    public func showsFoldedBar(card: Bool) -> Bool { collapsed || quiet(card: card) }

    /// The folded bar is the dimmed empty bar: nothing to address and Slack in view.
    public func showsEmptyBar(card: Bool) -> Bool {
        showsFoldedBar(card: card) && shown.isEmpty && statusOK && !hasProblem && !card
    }

    // MARK: Time

    /// Ends arrival marks and hints whose time is up.
    public mutating func tick(now: Date) {
        arrivals = arrivals.filter { $0.value.until > now }
        guard var h = hint else { return }
        if now >= h.expires.addingTimeInterval(Self.hintFade) {
            hint = nil
        } else if now >= h.expires, !h.fading {
            h.fading = true
            hint = h
        }
    }

    /// The next time `tick` changes something; nil when nothing is pending.
    public var nextDeadline: Date? {
        var deadlines = arrivals.values.map(\.until)
        if let h = hint { deadlines.append(h.fading ? h.expires.addingTimeInterval(Self.hintFade) : h.expires) }
        return deadlines.min()
    }
}
