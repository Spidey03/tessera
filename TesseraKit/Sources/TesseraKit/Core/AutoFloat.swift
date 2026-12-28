import Foundation

/// Decides when a tiled window that extends past the screen is auto-floated.
public enum AutoFloat {
    /// Overflow allowed before a window floats when the config omits the key.
    public static let defaultOverflowThreshold: Double = 5
    /// Accepted range for `autoFloatOverflowThreshold` (pixels).
    public static let overflowThresholdRange: ClosedRange<Double> = 0...500

    /// True when a window overflows the screen by more than `threshold` pixels.
    /// Exactly `threshold` is tolerated.
    public static func shouldAutoFloat(overflow: Double, threshold: Double) -> Bool {
        overflow > threshold
    }

    /// Whether a window of `width` × `height` can live in `tile`: it does not
    /// reach past the screen, and it fills at least half the tile each way.
    public static func fits(width: Double, height: Double, tile: Rect, screen: Rect, threshold: Double) -> Bool {
        let overflow = max(tile.x + width - (screen.x + screen.width), tile.y + height - (screen.y + screen.height))
        if shouldAutoFloat(overflow: overflow, threshold: threshold) { return false }
        guard tile.width > 0, tile.height > 0 else { return true }
        return width >= tile.width * 0.5 && height >= tile.height * 0.5
    }

    /// Resolves a raw config value. A missing, non-finite or out-of-range value
    /// falls back to `defaultOverflowThreshold`.
    public static func overflowThreshold(from raw: Double?) -> Double {
        guard let raw, raw.isFinite, overflowThresholdRange.contains(raw) else {
            return defaultOverflowThreshold
        }
        return raw
    }
}
