import Foundation
import Testing
@testable import ArgoCore

/// The window's state as a value: arrivals, unseen marks, the hint and its undo, fold rules.
@Suite struct PresenterTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func snapshot(_ items: [Item], status: SourceStatus? = nil, lastCheck: Date? = nil,
                  problem: UserMessage? = nil) -> SourceSnapshot {
        SourceSnapshot(rows: DisplayRow.build(items), status: status ?? .ok(lastCheck: t0), lastCheck: lastCheck,
                       problem: problem)
    }

    @Test func theFirstSnapshotMarksNothing() {
        var p = ListPresenter()
        let arrived1 = p.apply(snapshot([item(1), item(2)]), sourceId: 1, now: t0)
        #expect(!arrived1)
        #expect(p.arrivals.isEmpty)
        #expect(p.unseen.isEmpty)
        #expect(p.nextDeadline == nil)
    }

    @Test func aSecondArrivalKeepsItsOwnMarksForTheirFullTime() {
        var p = ListPresenter()
        p.apply(snapshot([item(1)]), sourceId: 1, now: t0)
        p.apply(snapshot([item(1), item(2)]), sourceId: 1, now: at(0))
        let b = DisplayRow.id(for: item(2)), c = DisplayRow.id(for: item(3))
        #expect(p.arrivals[b]?.until == at(5))

        p.apply(snapshot([item(1), item(2), item(3)]), sourceId: 1, now: at(4))
        #expect(p.arrivals[c]?.until == at(9))
        #expect(p.nextDeadline == at(5))

        p.tick(now: at(5))
        #expect(p.arrivals[b] == nil)
        #expect(p.arrivals[c] != nil)
        #expect(p.nextDeadline == at(9))
        p.tick(now: at(8.9))
        #expect(p.arrivals[c] != nil)
        p.tick(now: at(9))
        #expect(p.arrivals.isEmpty)
        #expect(p.unseen == [b, c])  // seen only when in view, not by time
    }

    @Test func anUpdatedConversationBumpsItsArrivalGeneration() throws {
        var p = ListPresenter()
        p.apply(snapshot([dm(1)]), sourceId: 1, now: t0)
        let row = DisplayRow.id(for: dm(1))

        let arrived2 = p.apply(snapshot([dm(1), dm(2)]), sourceId: 1, now: at(1))
        #expect(arrived2)
        let first = try #require(p.arrivals[row])
        #expect(first.kind == .updated)

        // Another message at 4 s: a new generation, and the marks last 5 s from then.
        p.apply(snapshot([dm(1), dm(2), dm(3)]), sourceId: 1, now: at(4))
        let second = try #require(p.arrivals[row])
        #expect(second.generation > first.generation)
        #expect(second.until == at(9))
        p.tick(now: at(6))
        #expect(p.arrivals[row] != nil)
        #expect(p.unseen == [row])

        // The same snapshot again is no arrival.
        let arrived3 = p.apply(snapshot([dm(1), dm(2), dm(3)]), sourceId: 1, now: at(7))
        #expect(!arrived3)
        #expect(p.arrivals[row]?.generation == second.generation)
    }

    @Test func aSourceSwitchClearsThePerListState() {
        var p = ListPresenter()
        p.apply(snapshot([], lastCheck: t0), sourceId: 1, now: t0)
        p.expand()
        #expect(p.openedEmpty)
        p.apply(snapshot([item(1), dm(2)], lastCheck: at(1)), sourceId: 1, now: at(1))
        let row = DisplayRow.build([item(1)])[0]
        p.addressed(row, now: at(2))
        #expect(!p.arrivals.isEmpty)
        #expect(!p.unseen.isEmpty)
        #expect(p.undoPending)
        #expect(p.lastCheck == at(1))

        // An old hint cannot undo on the new source, even before its first snapshot.
        let undone1 = p.undo(sourceId: 2, now: at(3))
        #expect(undone1 == nil)

        p.apply(snapshot([dm(5)], status: .signedOut), sourceId: 2, now: at(3))
        #expect(p.hint == nil)
        #expect(p.arrivals.isEmpty)
        #expect(p.unseen.isEmpty)
        #expect(p.lastCheck == nil)
        #expect(!p.openedEmpty)
        let undone2 = p.undo(sourceId: 2, now: at(3))
        #expect(undone2 == nil)
        let undone3 = p.undo(sourceId: 1, now: at(3))
        #expect(undone3 == nil)
        // The new source's first snapshot marks nothing either.
        #expect(p.nextDeadline == nil)
    }

    /// "Marked addressed" 6 s, "Back in the list" 2.6 s, then a 0.15 s fade.
    @Test func hintTimes() {
        var p = ListPresenter()
        let rows = DisplayRow.build([item(1)])
        p.apply(SourceSnapshot(rows: rows, status: .ok(lastCheck: t0)), sourceId: 1, now: t0)
        p.addressed(rows[0], now: t0)
        p.apply(SourceSnapshot(rows: [], status: .ok(lastCheck: t0)), sourceId: 1, now: t0)
        #expect(p.hint?.message == "Marked addressed: Lars Vane")
        #expect(p.nextDeadline == at(6))
        p.tick(now: at(5.9))
        #expect(p.hint?.fading == false)
        p.tick(now: at(6))
        #expect(p.hint?.fading == true)
        #expect(p.undoPending)  // ⌘Z still works while it fades
        #expect(p.nextDeadline == at(6 + ListPresenter.hintFade))
        p.tick(now: at(6 + ListPresenter.hintFade))
        #expect(p.hint == nil)
        let undone4 = p.undo(sourceId: 1, now: at(7))
        #expect(undone4 == nil)

        p.addressed(rows[0], now: at(10))
        let undone5 = p.undo(sourceId: 1, now: at(11))
        #expect(undone5 == rows[0].id)
        #expect(p.hint?.message == "Back in the list: Lars Vane")
        #expect(p.hint?.undo == nil)
        #expect(p.hint?.expires == at(13.6))
        // The row comes back without arrival marks.
        let arrived4 = p.apply(SourceSnapshot(rows: rows, status: .ok(lastCheck: t0)), sourceId: 1, now: at(11))
        #expect(!arrived4)
        #expect(p.arrivals.isEmpty)
        // Undo is one level.
        let undone6 = p.undo(sourceId: 1, now: at(12))
        #expect(undone6 == nil)
    }

    @Test func foldRules() {
        var p = ListPresenter()
        p.apply(snapshot([]), sourceId: 1, now: t0)
        #expect(p.quiet(card: false))
        #expect(p.showsEmptyBar(card: false))
        #expect(!p.showsFoldedBar(card: true))

        // A problem with the saved list keeps the window open on its banner.
        p.apply(snapshot([], problem: .saveFailed), sourceId: 1, now: t0)
        #expect(!p.quiet(card: false))
        #expect(!p.showsEmptyBar(card: false))
        p.fold()
        #expect(p.showsFoldedBar(card: false))
        #expect(!p.showsEmptyBar(card: false))

        // Signed out folds to the plain bar, never the dimmed one.
        p.apply(snapshot([], status: .signedOut), sourceId: 1, now: t0)
        #expect(p.showsFoldedBar(card: false))
        #expect(!p.showsEmptyBar(card: false))

        // Opened by hand, the empty window stays open until folded.
        p.apply(snapshot([]), sourceId: 1, now: t0)
        p.expand()
        #expect(!p.showsFoldedBar(card: false))
        p.fold()
        #expect(p.showsEmptyBar(card: false))

        // Rows keep it open; a pending undo keeps the empty list open.
        p.expand()
        p.fold()
        p.unfold()
        p.apply(snapshot([item(1)]), sourceId: 1, now: t0)
        #expect(!p.quiet(card: false))
        p.addressed(DisplayRow.build([item(1)])[0], now: t0)
        p.apply(snapshot([]), sourceId: 1, now: t0)
        #expect(!p.quiet(card: false))
        p.tick(now: at(10))
        #expect(p.quiet(card: false))
    }

    @Test func seenMarksAndRemovedRows() {
        var p = ListPresenter()
        p.apply(snapshot([item(1)]), sourceId: 1, now: t0)
        p.apply(snapshot([item(1), item(2), item(3)]), sourceId: 1, now: t0)
        let two = DisplayRow.id(for: item(2)), three = DisplayRow.id(for: item(3))
        #expect(p.unseen == [two, three])
        #expect(p.sightToken == 1)
        p.markSeen([two])
        #expect(p.unseen == [three])
        // A row that leaves the list takes its marks with it.
        p.apply(snapshot([item(1), item(2)]), sourceId: 1, now: at(1))
        #expect(p.unseen.isEmpty)
        #expect(p.arrivals[three] == nil)
    }

    @Test func aSignedOutSnapshotKeepsTheLastCheck() {
        var p = ListPresenter()
        p.apply(snapshot([], lastCheck: at(-60)), sourceId: 1, now: t0)
        p.apply(snapshot([], status: .signedOut), sourceId: 1, now: t0)
        #expect(p.lastCheck == at(-60))
    }
}
