import AppKit

extension Motion {
    /// The system's Reduce Motion setting, for code outside a view: the model's animations,
    /// which also decide whether the panel glides. Views read SwiftUI's
    /// `accessibilityReduceMotion` environment value, which follows the same setting.
    @MainActor static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}
