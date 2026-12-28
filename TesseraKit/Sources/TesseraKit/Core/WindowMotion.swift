import Foundation

/// One window gliding from a frame to another. Position and size move together,
/// so a tile grows into its new place instead of jumping to its final size first.
///
/// The frame is a function of time, not of a step count: a caller that is late,
/// or skips samples because an app is slow, still shows the right frame.
public struct WindowMotion: Equatable, Sendable {
    private enum Shape: Equatable, Sendable {
        case curve(AnimationCurve)
        /// Picks up from a glide that was interrupted. The value is the distance
        /// each component would cover at its starting speed.
        case continuing(Rect)
    }

    public let from: Rect
    public let to: Rect
    /// When the window starts moving, on the caller's clock.
    public let start: TimeInterval
    public let duration: TimeInterval
    private let shape: Shape

    public init(from: Rect, to: Rect, start: TimeInterval, duration: TimeInterval, curve: AnimationCurve) {
        self.init(from: from, to: to, start: start, duration: duration, shape: .curve(curve))
    }

    private init(from: Rect, to: Rect, start: TimeInterval, duration: TimeInterval, shape: Shape) {
        self.from = from
        self.to = to
        self.start = start
        self.duration = max(0, duration)
        self.shape = shape
    }

    public func isFinished(at time: TimeInterval) -> Bool {
        time >= start + duration
    }

    public func frame(at time: TimeInterval) -> Rect {
        guard !isFinished(at: time) else { return to }
        let t = max(0, (time - start) / duration)
        switch shape {
        case let .curve(curve):
            let progress = curve.value(at: t)
            return Rect.combine(from, to) { $0 + ($1 - $0) * progress }
        case let .continuing(speed):
            // Cubic Hermite from `from` at `speed` to a standstill at `to`.
            let progress = t * t * (3 - 2 * t)
            let carried = t * (1 - t) * (1 - t)
            return Rect.combine(Rect.combine(from, to) { $0 + ($1 - $0) * progress }, speed) { $0 + $1 * carried }
        }
    }

    /// Change the destination mid-flight. The window keeps its place and its
    /// speed, so a held resize key reads as one movement and not as a series of
    /// starts. It never moves past the new destination.
    public func redirected(to target: Rect, at time: TimeInterval, duration: TimeInterval) -> WindowMotion {
        let position = frame(at: time)
        let sample = 0.001
        let next = frame(at: time + sample)
        let travelled = Rect.combine(position, next) { ($1 - $0) / sample * duration }
        let distance = Rect.combine(position, target) { $1 - $0 }
        // A cubic overshoots when it starts faster than three times the distance,
        // or away from the target.
        let speed = Rect.combine(travelled, distance) { $1 >= 0 ? min(max($0, 0), 3 * $1) : max(min($0, 0), 3 * $1) }
        return WindowMotion(from: position, to: target, start: time, duration: duration, shape: .continuing(speed))
    }
}

extension Rect {
    static func combine(_ a: Rect, _ b: Rect, _ transform: (Double, Double) -> Double) -> Rect {
        Rect(x: transform(a.x, b.x), y: transform(a.y, b.y),
             width: transform(a.width, b.width), height: transform(a.height, b.height))
    }

    /// Apps report whole points, so a window in place is up to one off its tile.
    public func isWithinAPoint(of other: Rect) -> Bool {
        abs(x - other.x) <= 1 && abs(y - other.y) <= 1
            && abs(width - other.width) <= 1 && abs(height - other.height) <= 1
    }

    /// The nearest whole-point rect. Edges are rounded, not sizes, so an edge
    /// that stands still during a glide does not jitter.
    public var roundedEdges: Rect {
        let left = x.rounded(), top = y.rounded()
        return Rect(x: left, y: top, width: (x + width).rounded() - left, height: (y + height).rounded() - top)
    }
}
