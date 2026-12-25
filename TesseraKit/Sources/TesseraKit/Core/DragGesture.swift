/// What the user did to a window with the mouse, inferred from its frame before
/// and after the drag.
public enum DragGesture: Equatable, Sendable {
    /// The window kept its size and changed position.
    case move
    /// One or more edges moved. Each value is how far that edge travelled, in
    /// screen coordinates (positive = right/down); 0 means it stayed put.
    case resize(left: Double, right: Double, top: Double, bottom: Double)

    /// Edge travel below this many points is jitter, not intent.
    public static let tolerance: Double = 4

    /// Nil when nothing moved further than `tolerance`.
    public static func classify(from old: Rect, to new: Rect) -> DragGesture? {
        func significant(_ value: Double) -> Double { abs(value) > tolerance ? value : 0 }

        if abs(new.width - old.width) <= tolerance, abs(new.height - old.height) <= tolerance {
            let moved = significant(new.x - old.x) != 0 || significant(new.y - old.y) != 0
            return moved ? .move : nil
        }
        return .resize(left: significant(new.x - old.x),
                       right: significant((new.x + new.width) - (old.x + old.width)),
                       top: significant(new.y - old.y),
                       bottom: significant((new.y + new.height) - (old.y + old.height)))
    }
}
