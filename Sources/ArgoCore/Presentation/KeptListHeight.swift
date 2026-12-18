// CoreGraphics for `CGFloat` only (see WindowRules.swift).
import CoreGraphics

/// The list's last measured content height, which a list shown again starts at, so it is laid
/// out once at its real size instead of at its full content height first (reopening the window,
/// Undo of the last row). Measured for some rows, it is only right for those rows: once the list
/// has emptied, a list of other rows (the first arrival) starts at no height and is measured
/// from its rows in the same pass, so the window changes once (docs/SwiftUI rendering.md
/// "First arrival after the list emptied").
public struct KeptListHeight: Equatable, Sendable {
    public private(set) var height: CGFloat = 0
    /// The rows `height` was measured for.
    private var rows: [String] = []
    /// The list measured no rows since.
    private var emptied = false

    public init() {}

    /// A measure of the list's content: `rows` are the rows shown. A list fading out on its last
    /// removal measures 0, which keeps the height of the rows it had.
    public mutating func measured(_ value: CGFloat, rows: [String]) {
        guard value > 0 else {
            emptied = true
            return
        }
        height = value
        self.rows = rows
        emptied = false
    }

    /// The height a list of `rows` starts at.
    public func start(for rows: [String]) -> CGFloat {
        emptied && rows != self.rows ? 0 : height
    }
}
