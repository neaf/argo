// CoreGraphics for its geometry types only (no drawing, no window server): with Foundation
// alone they lack their accessors, and the release build's cross-module optimisation crashed
// on a `CGRect` the app sees through CoreGraphics and this module did not.
import CoreGraphics
import Foundation

/// Where the panel sits and what a menu-bar click does, as plain geometry: the AppKit shell
/// passes screen frames in and applies the answer (docs/AppKit panel and menu bar.md).
/// Points are screen coordinates with the origin bottom-left, as AppKit has them.
public enum WindowRules {
    /// The default anchor sits this far in from the right and down from the top of the visible
    /// area of the screen with the menu bar.
    public static let defaultInset = CGSize(width: 14, height: 12)
    /// Under this much pointer travel a press on the header or the folded bar is a click.
    public static let dragThreshold: CGFloat = 3

    /// The panel's top-right corner (its anchor) when nothing is saved, or the saved one is on
    /// a screen that is gone.
    public static func defaultAnchor(menuBarScreen visible: CGRect) -> CGPoint {
        CGPoint(x: visible.maxX - defaultInset.width, y: visible.maxY - defaultInset.height)
    }

    /// The visible frame holding `point` (1 pt of slack for a point on the edge).
    public static func screen(containing point: CGPoint, in screens: [CGRect]) -> CGRect? {
        screens.first { $0.insetBy(dx: -1, dy: -1).contains(point) }
    }

    /// Keeps the whole header bar (`width` by `headerHeight` below and left of the anchor) on
    /// the screen's visible area.
    public static func clamp(_ anchor: CGPoint, to visible: CGRect, width: CGFloat, headerHeight: CGFloat) -> CGPoint {
        CGPoint(x: min(max(anchor.x, visible.minX + width), visible.maxX),
                y: min(max(anchor.y, visible.minY + headerHeight), visible.maxY))
    }

    /// The anchor at launch and after a screen change: the saved one clamped to its screen, or
    /// the default on the first screen (the one with the menu bar). Nil without screens.
    public static func dock(saved: CGPoint?, screens: [CGRect], width: CGFloat, headerHeight: CGFloat) -> CGPoint? {
        guard let menuBar = screens.first else { return nil }
        if let saved, let screen = screen(containing: saved, in: screens) {
            return clamp(saved, to: screen, width: width, headerHeight: headerHeight)
        }
        return defaultAnchor(menuBarScreen: menuBar)
    }

    /// The list fits below the header and the status strip wherever the panel sits:
    /// max(160, min(0.6 of the screen's visible height, 540, space below the anchor - 110)).
    public static func maxListHeight(anchor: CGPoint, visible: CGRect) -> CGFloat {
        max(160, min(visible.height * 0.6, 540, anchor.y - visible.minY - 110))
    }

    /// The setup and tips cards scroll past this height, so they end above the screen's bottom
    /// with the header and the step strip: max(160, space below the anchor - 80).
    public static func maxCardHeight(anchor: CGPoint, visible: CGRect) -> CGFloat {
        max(160, anchor.y - visible.minY - 80)
    }

    /// The panel's frame for a content size: its top-right corner on the anchor, so it grows
    /// down and to the left in every state.
    public static func frame(size: CGSize, anchor: CGPoint) -> CGRect {
        CGRect(origin: CGPoint(x: anchor.x - size.width, y: anchor.y - size.height), size: size)
    }

    /// A press that moved this far (screen points) is a drag; less is a click.
    public static func isDrag(_ travel: CGSize) -> Bool {
        (travel.width * travel.width + travel.height * travel.height).squareRoot() >= dragThreshold
    }

    /// What a press on the menu-bar item does.
    public enum MenuBarAction: Equatable, Sendable {
        /// Open the item's menu.
        case menu
        /// Show the hidden panel, open.
        case show
        /// Unfold the folded or quiet panel.
        case open
        /// Fold the open panel into its bar.
        case fold
    }

    /// Right-click, Option-click and Control-click open the menu. Command-click never reaches
    /// the app (macOS keeps it for moving menu-bar items), so Command is not a menu key: a
    /// press with it, if one arrives, toggles like a plain click.
    public static func menuBarAction(rightButton: Bool, option: Bool, control: Bool,
                                     panelVisible: Bool, folded: Bool) -> MenuBarAction {
        if rightButton || option || control { return .menu }
        if !panelVisible { return .show }
        return folded ? .open : .fold
    }
}
