import CoreGraphics
import Foundation
import TesseraKit

/// Pure window classification used to decide which windows the tiler tiles.
/// Operates on primitive values so it can be unit-tested without AX elements.
public enum WindowFilter {

    /// Only `AXWindow` elements are tileable.
    public static func isStandardRole(_ role: String?) -> Bool {
        role == "AXWindow"
    }

    /// True when `subrole` is in the configured exclusion set.
    public static func isExcludedSubrole(_ subrole: String?, excluded: Set<String>) -> Bool {
        guard let subrole else { return false }
        return excluded.contains(subrole)
    }

    /// Combined tileability check: standard role, non-excluded subrole, and a
    /// non-zero size (hidden/off-stage windows report zero dimensions).
    public static func isTileable(
        role: String?,
        subrole: String?,
        size: CGSize,
        excludedSubroles: Set<String>
    ) -> Bool {
        guard isStandardRole(role) else { return false }
        guard !isExcludedSubrole(subrole, excluded: excludedSubroles) else { return false }
        return size.width > 0 && size.height > 0
    }

    /// True when the window server lists `windowNumber` as on screen. Unknown
    /// counts as on screen: a missing window number or a failed query must not
    /// stop Tessera from tiling.
    public static func isOnScreen(windowNumber: CGWindowID?, onScreenIDs: Set<CGWindowID>?) -> Bool {
        guard let windowNumber, let onScreenIDs else { return true }
        return onScreenIDs.contains(windowNumber)
    }

    /// Whether a window belongs in the current layout as far as Spaces go. A
    /// native fullscreen window owns its own Space and must not be resized; a
    /// window that is not on screen (another Space, or a hidden app) would
    /// leave an empty tile.
    public static func isOnCurrentSpace(isFullScreen: Bool, isOnScreen: Bool) -> Bool {
        !isFullScreen && isOnScreen
    }
}
