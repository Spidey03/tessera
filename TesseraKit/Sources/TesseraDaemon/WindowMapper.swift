import AppKit
import ApplicationServices
import CoreGraphics
import TesseraKit
import TesseraSystem

public struct WindowMapper: Sendable {
    private var mapping: [String: MacWindow] = [:]

    public init(realWindows: [MacWindow]) {
        for win in realWindows {
            mapping[win.id] = win
        }
    }

    // MARK: - Split state identity

    /// Re-key captured split states from this pass's `MacWindow.id`s onto stable
    /// identities.
    ///
    /// `id` is the `AXUIElement` pointer, rebuilt on every discovery pass, so
    /// split states keyed on it match nothing on the next tile. `identity` picks
    /// the window identity: `splitIdentity` (window number) for live re-tiles, or
    /// `stableID` for anything written to `state.json`.
    ///
    /// Entries naming an unknown or ambiguous window are dropped; the node then
    /// falls back to its default ratio rather than attaching a weight to the wrong
    /// node.
    public func stabilizeSplitStates(_ states: [String: SplitState],
                                     identity: (MacWindow) -> String = { $0.splitIdentity }) -> [String: SplitState] {
        let table = SplitStateMapper.unambiguousMap(mapping.map { (from: $0.key, to: identity($0.value)) })
        return SplitStateMapper.rekey(states) { table[$0] }
    }

    /// Inverse of `stabilizeSplitStates`: re-key stable identities back onto this
    /// pass's ids, so a state captured before a re-tile can be applied to the tree
    /// built from freshly discovered windows. `identity` must match the one used
    /// when the states were stabilized.
    public func resolveSplitStates(_ states: [String: SplitState],
                                   identity: (MacWindow) -> String = { $0.splitIdentity }) -> [String: SplitState] {
        let table = SplitStateMapper.unambiguousMap(mapping.map { (from: identity($0.value), to: $0.key) })
        return SplitStateMapper.rekey(states) { table[$0] }
    }

    public func focusWindow(id: String) -> Bool {
        guard let macWin = mapping[id] else { return false }
        let appElement = AXUIElementCreateApplication(macWin.appPID)
        // Set the focused window on the app element (window-level kAXFocusedAttribute is read-only)
        AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, macWin.windowRef)
        // Activate the app to bring it forward
        NSRunningApplication(processIdentifier: macWin.appPID)?.activate()
        // `activate` is only a request, which macOS may ignore.
        AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        print("[focus] set focused window: \(macWin.appName) \"\(macWin.title)\"")
        return true
    }

    public var allWindows: [MacWindow] {
        Array(mapping.values)
    }

    public func window(withID id: String) -> MacWindow? { mapping[id] }

    /// Note where windows are now without moving them.
    public mutating func updateFrames(_ frames: [WindowHandle: CGRect]) {
        for (id, window) in mapping {
            guard let frame = frames[window.ref] else { continue }
            mapping[id]?.position = frame.origin
            mapping[id]?.size = frame.size
        }
    }

    /// Put windows whose size is already right at their tiles.
    public mutating func moveWindows(to targets: [String: CGRect]) {
        for (id, target) in targets { mapping[id]?.setPosition(target.origin) }
    }

    @discardableResult
    public mutating func setWindowFrame(id: String, _ frame: CGRect) -> Bool {
        guard var macWin = mapping[id] else { return false }
        macWin.setPosition(frame.origin)
        macWin.setSize(frame.size)
        mapping[id] = macWin
        return true
    }

    public var pureWindows: [Window] {
        // Sort by position (top-to-bottom, left-to-right) so the BSP tree
        // layout is deterministic and stable across consecutive tiles.
        mapping.values
            .sorted { a, b in
                if a.position.y != b.position.y { return a.position.y < b.position.y }
                if a.position.x != b.position.x { return a.position.x < b.position.x }
                return (a.appName, a.title) < (b.appName, b.title)
            }
            .map { Window(id: $0.id) }
    }

    /// Works out which windows go where, without moving any.
    ///
    /// - Parameter resizing: give each window its tile's size now, and see what it
    ///   made of it. Without this nothing is touched: windows that can be resized
    ///   are assumed to fit, and the caller checks once they have arrived.
    public mutating func computeLayout(_ layout: [(Window, Rect)], screenRect: Rect, overflowThreshold: Double,
                                       resizing: Bool) -> (targets: [String: CGRect], floatedIDs: Set<String>) {
        var targets: [String: CGRect] = [:]
        var floatedIDs: Set<String> = []

        for (pureWin, rect) in layout {
            guard var macWin = mapping[pureWin.id] else {
                print("[mapper]   SKIP: \(pureWin.id) not found in mapping")
                continue
            }
            let cgRect = CGRect(rect)
            let size: CGSize
            if resizing {
                macWin.setSize(cgRect.size)
                mapping[pureWin.id] = macWin
                size = macWin.actualSize() ?? cgRect.size
            } else {
                size = macWin.isResizable() ? cgRect.size : macWin.size
            }

            if AutoFloat.fits(width: size.width, height: size.height, tile: rect,
                              screen: screenRect, threshold: overflowThreshold) {
                targets[pureWin.id] = cgRect
                print("[mapper]   \(macWin.appName): \"\(macWin.title)\" → tile \(rect)")
            } else {
                floatedIDs.insert(pureWin.id)
                print("[mapper]   \(macWin.appName): \"\(macWin.title)\" → auto-float: \(Int(size.width))x\(Int(size.height)) does not fit \(rect)")
            }
        }
        print("[mapper] layout computed: \(targets.count) to tile, \(floatedIDs.count) floated")
        return (targets, floatedIDs)
    }

    @discardableResult
    public mutating func centerOnScreen(id: String, screenRect: Rect, staggerIndex: Int = 0) -> Bool {
        guard var macWin = mapping[id] else { return false }
        let actual = macWin.actualSize() ?? macWin.size
        let pos = screenCenter(size: actual, screenRect: screenRect, staggerIndex: staggerIndex)
        if macWin.setPosition(pos) {
            mapping[id] = macWin
            print("[mapper]   \(macWin.appName): \"\(macWin.title)\" → centered on screen at (\(Int(pos.x)),\(Int(pos.y)))")
            return true
        }
        return false
    }

    @discardableResult
    public mutating func place(id: String, rect: Rect) -> Bool {
        guard var macWin = mapping[id] else { return false }
        macWin.setSize(CGSize(width: rect.width, height: rect.height))
        _ = macWin.setPosition(CGPoint(x: rect.x, y: rect.y))
        mapping[id] = macWin
        print("[mapper]   \(macWin.appName): \"\(macWin.title)\" → restored float at (\(Int(rect.x)),\(Int(rect.y))) \(Int(rect.width))x\(Int(rect.height))")
        return true
    }

    private func screenCenter(size: CGSize, screenRect: Rect, staggerIndex: Int = 0) -> CGPoint {
        let top = screenRect.y
        let cx = screenRect.x + (screenRect.width - Double(size.width)) / 2
        let cy = top + (screenRect.height - Double(size.height)) / 2
        let staggerOffset: CGFloat = 28 * CGFloat(staggerIndex)
        return CGPoint(x: max(cx + staggerOffset, 0), y: max(cy + staggerOffset, top))
    }
}

extension MacWindow {
    var id: String {
        let ptr = Unmanaged<AXUIElement>.passUnretained(windowRef).toOpaque()
        return "\(ptr)"
    }
}

extension CGRect {
    init(_ rect: Rect) {
        self.init(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }
}

extension Rect {
    init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }
}
