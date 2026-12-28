/// A window on a workspace that is not showing. It is parked at a screen corner
/// and put back at `frame` when its workspace is shown.
public struct ParkedWindow: Equatable, Sendable {
    public var displayID: UInt32
    public var workspace: WorkspaceID
    public var frame: Rect

    public init(displayID: UInt32, workspace: WorkspaceID, frame: Rect) {
        self.displayID = displayID
        self.workspace = workspace
        self.frame = frame
    }
}

/// The layout of a workspace at the moment it was left.
public struct WorkspaceMemory: Equatable, Sendable {
    /// Tiled windows in layout order.
    public var order: [String]
    public var splitStates: [String: SplitState]
    public var focused: String?

    public init(order: [String] = [], splitStates: [String: SplitState] = [:], focused: String? = nil) {
        self.order = order
        self.splitStates = splitStates
        self.focused = focused
    }
}

/// A numbered workspace on a display. The first ones are the display's macOS
/// Spaces; higher numbers are Tessera's own.
public enum WorkspaceID: Hashable, Sendable {
    /// A macOS Space, by its window server ID.
    case space(Int)
    /// Shown on top of a Space, whose own windows are parked meanwhile.
    case virtual(Int)

    /// What `number` stands for on a display with these Spaces.
    public init(number: Int, spaces: [Int]) {
        self = spaces.indices.contains(number - 1) ? .space(spaces[number - 1]) : .virtual(number)
    }

    /// The number the user sees; nil for a Space that no longer exists.
    public func number(spaces: [Int]) -> Int? {
        switch self {
        case let .space(id): spaces.firstIndex(of: id).map { $0 + 1 }
        case let .virtual(number): number
        }
    }
}

/// Which windows are parked, and what each display shows.
///
/// Only parked windows are recorded. Every other window belongs to the Space it
/// is on, or to the virtual workspace shown there, so new windows and windows
/// dragged elsewhere need no bookkeeping. Windows are keyed on
/// `MacWindow.splitIdentity`.
public struct VirtualWorkspaces: Equatable, Sendable {
    public static let numbers = 1...9

    public private(set) var parked: [String: ParkedWindow] = [:]
    /// The virtual workspace shown on a display, if any.
    private var virtual: [UInt32: Int] = [:]
    private var previous: [UInt32: WorkspaceID] = [:]
    private var memories: [UInt32: [WorkspaceID: WorkspaceMemory]] = [:]

    public init() {}

    /// The number in an action such as `workspace3`, given the prefix `workspace`.
    public static func number(in action: String, prefix: String) -> Int? {
        guard action.hasPrefix(prefix), let number = Int(action.dropFirst(prefix.count)),
              numbers.contains(number) else { return nil }
        return number
    }

    /// What a display shows while on `space`.
    public func active(on displayID: UInt32, space: Int) -> WorkspaceID {
        virtual[displayID].map(WorkspaceID.virtual) ?? .space(space)
    }

    /// What the display showed before.
    public func previous(on displayID: UInt32) -> WorkspaceID? { previous[displayID] }

    public func memory(of workspace: WorkspaceID, on displayID: UInt32) -> WorkspaceMemory {
        memories[displayID]?[workspace] ?? WorkspaceMemory()
    }

    public mutating func park(_ window: String, _ entry: ParkedWindow) {
        parked[window] = entry
    }

    /// Record that a display went from one workspace to another. `leaving`
    /// describes `old`; its windows have to be `park`ed separately if they are
    /// on the same Space. Returns the windows to put back on screen.
    public mutating func activate(_ new: WorkspaceID, from old: WorkspaceID, on displayID: UInt32,
                                  leaving: WorkspaceMemory) -> [String: ParkedWindow] {
        guard new != old else { return [:] }
        memories[displayID, default: [:]][old] = leaving
        previous[displayID] = old
        if case let .virtual(number) = new { virtual[displayID] = number } else { virtual[displayID] = nil }
        return unpark { $0.displayID == displayID && $0.workspace == new }
    }

    /// Windows of disconnected displays, and of virtual workspaces whose number
    /// now belongs to a Space, have nowhere to come back to: return them, to be
    /// put back on screen.
    public mutating func releaseOrphans(spaceCounts: [UInt32: Int]) -> [String: ParkedWindow] {
        unpark { entry in
            guard let count = spaceCounts[entry.displayID] else { return true }
            if case let .virtual(number) = entry.workspace { return number <= count }
            return false
        }
    }

    /// Forget parked windows that were closed.
    public mutating func forget(where isGone: (String) -> Bool) {
        parked = parked.filter { !isGone($0.key) }
    }

    private mutating func unpark(where matches: (ParkedWindow) -> Bool) -> [String: ParkedWindow] {
        let restored = parked.filter { matches($0.value) }
        for window in restored.keys { parked[window] = nil }
        return restored
    }
}

/// Where to put windows that should not be seen.
public enum ParkingSpot {
    /// macOS brings a window back if no part of it is on a screen.
    static let sliver: Double = 1

    /// Origin that leaves only a corner pixel of a `width` x `height` window on
    /// `display`. Uses the bottom corner whose outside is free, because beside
    /// another display the window would show up there.
    public static func origin(width: Double, height: Double, on display: Rect,
                              allDisplays: [Rect]) -> (x: Double, y: Double) {
        let y = display.y + display.height - sliver
        let right = display.x + display.width - sliver
        let left = display.x - width + sliver
        func visibleArea(x: Double) -> Double {
            allDisplays.reduce(0) { sum, d in
                let w = min(x + width, d.x + d.width) - max(x, d.x)
                let h = min(y + height, d.y + d.height) - max(y, d.y)
                return sum + max(0, w) * max(0, h)
            }
        }
        return (visibleArea(x: right) <= visibleArea(x: left) ? right : left, y)
    }

    /// Whether a window is out of sight in a corner. Allows for apps that keep
    /// a bit more of their window on screen than asked.
    public static func isParked(_ frame: Rect, allDisplays: [Rect]) -> Bool {
        let visible = 60.0
        return allDisplays.allSatisfy { d in
            let w = min(frame.x + frame.width, d.x + d.width) - max(frame.x, d.x)
            let h = min(frame.y + frame.height, d.y + d.height) - max(frame.y, d.y)
            return w <= 0 || h <= 0 || (w <= visible && h <= visible)
        }
    }

    /// Where a parked window comes back: its old frame, or centered when that is
    /// not on `display` (the display was replaced or changed resolution).
    public static func returnFrame(_ frame: Rect, on display: Rect) -> Rect {
        let (cx, cy) = (frame.x + frame.width / 2, frame.y + frame.height / 2)
        if cx >= display.x, cx < display.x + display.width, cy >= display.y, cy < display.y + display.height {
            return frame
        }
        return Rect(x: display.x + max(0, (display.width - frame.width) / 2),
                    y: display.y + max(0, (display.height - frame.height) / 2),
                    width: frame.width, height: frame.height)
    }
}
