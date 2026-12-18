// CoreGraphics for `CGFloat`.
import CoreGraphics
import Testing
@testable import ArgoCore

/// The height a list shown again starts at (docs/SwiftUI rendering.md "First arrival after the
/// list emptied").
@Suite struct KeptListHeightTests {
    @Test func reopeningTheSameRowsStartsAtTheirHeight() {
        var kept = KeptListHeight()
        #expect(kept.start(for: ["a"]) == 0)
        kept.measured(450, rows: ["a", "b", "c"])
        #expect(kept.start(for: ["a", "b", "c"]) == 450)
        // Rows that changed while folded, without the list emptying: the last height, as before.
        #expect(kept.start(for: ["a", "b"]) == 450)
    }

    @Test func undoOfTheLastRowStartsAtItsHeight() {
        var kept = KeptListHeight()
        kept.measured(99.5, rows: ["maya"])
        kept.measured(0, rows: [])
        #expect(kept.start(for: ["maya"]) == 99.5)
    }

    /// The first arrival after the list emptied is measured from its own rows, so the window
    /// changes once instead of to the old list's height and back.
    @Test func newRowsAfterTheListEmptiedStartAtNoHeight() {
        var kept = KeptListHeight()
        kept.measured(450, rows: ["a", "b", "c", "d"])
        kept.measured(0, rows: [])
        #expect(kept.start(for: ["new"]) == 0)
        kept.measured(100, rows: ["new"])
        #expect(kept.start(for: ["new"]) == 100)
    }
}
