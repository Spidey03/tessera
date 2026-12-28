/// A split's persisted state: how much of the parent rect the FIRST child gets
/// (`ratio`) and which way the split points (`orientation`).
public struct SplitState: Codable, Sendable, Equatable {
    public var ratio: Double
    public var orientation: SplitType

    public init(ratio: Double, orientation: SplitType) {
        self.ratio = ratio
        self.orientation = orientation
    }
}

public final class Workspace: @unchecked Sendable {
    public let monitorRect: Rect
    public let config: TesseraConfig
    public private(set) var root: TreeNode?
    public private(set) var nextSplit: SplitType
    /// Layout mode last applied via `applyPreset` (nil until tiled). Drives
    /// whether split ratios are meaningful: only the bsp tree recomputes
    /// geometry from `node.ratio` (reflow), masterStack/columns store geometry
    /// on leaves and ignore ratios.
    public private(set) var currentMode: LayoutMode?

    public init(monitorRect: Rect, config: TesseraConfig = TesseraConfig()) {
        self.monitorRect = monitorRect
        self.config = config
        self.nextSplit = config.initialSplit
    }

    // MARK: - Public API

    public func addWindow(_ window: Window) {
        let gap = config.gapSize / 2.0

        guard let currentRoot = root else {
            let usable = monitorRect.inset(by: config.outerGap)
            var w = window
            w.rect = usable.inset(by: gap)
            root = TreeNode(rect: usable, window: w, isFocused: true)
            return
        }

        let target = findLargestLeaf(currentRoot)
        let oldWindow = target.window!
        let oldRect = target.rect

        let splitDir: SplitType = target.rect.width >= target.rect.height ? .vertical : .horizontal
        let existingRect: Rect
        let newRect: Rect

        if splitDir == .vertical {
            let split = oldRect.splitVertical()
            existingRect = split.left
            newRect = split.right
        } else {
            let split = oldRect.splitHorizontal()
            existingRect = split.top
            newRect = split.bottom
        }

        let existingInset = existingRect.inset(by: gap)
        let newInset = newRect.inset(by: gap)

        var updatedExisting = oldWindow
        updatedExisting.rect = existingInset

        var updatedNew = window
        updatedNew.rect = newInset

        print("[bsp] add \(window.id) — split=\(splitDir) oldRect=\(oldRect) existing=\(existingRect)→\(existingInset) new=\(newRect)→\(newInset)")

        target.window = nil
        target.splitType = splitDir
        target.leftChild = TreeNode(rect: existingRect, window: updatedExisting, isFocused: !config.newWindowFocus)
        target.rightChild = TreeNode(rect: newRect, window: updatedNew, isFocused: config.newWindowFocus)
    }

    @discardableResult
    public func removeWindow(id: String) -> Window? {
        guard let currentRoot = root else { return nil }

        guard let (target, parent) = findPathToLeaf(currentRoot, windowId: id) else {
            return nil
        }

        let removed = target.window

        guard let parentNode = parent else {
            root = nil
            nextSplit = config.initialSplit
            return removed
        }

        let surviving: TreeNode
        if parentNode.leftChild === target {
            surviving = parentNode.rightChild!
        } else {
            surviving = parentNode.leftChild!
        }

        // The survivor inherits the space *both* children shared, not the half it
        // already occupies — otherwise removing one side of a split leaves the
        // other stranded at half width instead of expanding into the gap.
        let vacatedRect = parentNode.rect

        parentNode.window = surviving.window
        parentNode.leftChild = surviving.leftChild
        parentNode.rightChild = surviving.rightChild
        parentNode.splitType = surviving.splitType
        // Carry the ratio too: when the survivor is itself a split, its own
        // children are re-laid-out below and would otherwise fall back to 50/50.
        parentNode.ratio = surviving.ratio
        parentNode.isFocused = true

        // Reflow rather than trusting the stored rects. When the survivor is a
        // leaf this re-derives its gap-inset window rect across the whole
        // vacated area; when it is a subtree it recursively re-derives every
        // descendant, which copying the fields alone would leave stale.
        reflow(parentNode, in: vacatedRect, gap: config.gapSize / 2.0)

        return removed
    }

    @discardableResult
    public func focusWindow(id: String) -> Bool {
        clearFocus(root)
        return setFocusByID(root, windowId: id)
    }

    /// Flip the split orientation of the focused window's parent node
    /// (vertical ↔ horizontal) and reflow the subtree within the parent's rect.
    /// Returns false when the focused window has no parent split to toggle.
    @discardableResult
    public func toggleSplitDirection() -> Bool {
        guard let currentRoot = root,
              let focusedID = focusedWindowID,
              let (_, parent) = findPathToLeaf(currentRoot, windowId: focusedID),
              let parentNode = parent else { return false }

        let gap = config.gapSize / 2.0
        parentNode.splitType = parentNode.splitType == .vertical ? .horizontal : .vertical
        reflow(parentNode, in: parentNode.rect, gap: gap)
        print("[bsp] toggle split → \(parentNode.splitType?.description ?? "?") on \(parentNode.rect)")
        return true
    }

    /// Nudge the split ratio of the focused window's parent by `delta`, clamped
    /// to [config.splitMinRatio, config.splitMaxRatio], and reflow the subtree.
    /// A POSITIVE `delta` always grows the focused window's share (regardless
    /// of which side of the split it sits on); negative shrinks.
    /// Returns false when the focused window has no parent split to resize.
    @discardableResult
    public func resizeSplit(delta: Double) -> Bool {
        guard let currentRoot = root,
              let focusedID = focusedWindowID,
              let (_, parent) = findPathToLeaf(currentRoot, windowId: focusedID),
              let parentNode = parent else { return false }

        let gap = config.gapSize / 2.0
        let focusedIsFirst = containsWindowID(parentNode.leftChild, windowId: focusedID)
        let applied = focusedIsFirst ? delta : -delta
        let current = parentNode.ratio ?? 0.5
        let clamped = min(max(current + applied, config.splitMinRatio), config.splitMaxRatio)
        parentNode.ratio = clamped
        reflow(parentNode, in: parentNode.rect, gap: gap)
        print("[bsp] resize split → \(clamped) on \(parentNode.rect)")
        return true
    }

    /// Snapshot every internal node's split state (ratio + orientation), keyed by a
    /// node-identity string. The identity is `"<leftmost|<rightmost>"` of the
    /// node's direct children's leftmost leaf windows: unique per node and
    /// stable while those two leaves exist — so surviving splits keep their
    /// weights even when windows elsewhere in the tree are added or removed.
    /// Only meaningful in bsp mode (masterStack/columns ignore ratios).
    ///
    /// The ids are whatever the caller supplied. The daemon passes volatile
    /// `AXUIElement` pointers, so it re-keys these to stable identities before
    /// they cross a tile boundary — see `SplitStateKey`.
    public func captureSplitState() -> [String: SplitState] {
        guard currentMode == .bsp else { return [:] }
        var states: [String: SplitState] = [:]
        forEachInternalNode(root) { node in
            guard let leftmost = leftmostLeafWindowID(node.leftChild),
                  let rightmost = leftmostLeafWindowID(node.rightChild) else { return }
            states[SplitStateKey.make(left: leftmost, right: rightmost)] = SplitState(
                ratio: node.ratio ?? 0.5,
                orientation: node.splitType ?? .vertical
            )
        }
        return states
    }

    /// Restore split states captured by `captureSplitState`. Nodes whose identity
    /// key is absent (new splits after an add, reshaped subtrees) keep the
    /// default 50/50 + geometry-derived orientation. Reflows the bsp tree so
    /// leaf geometry reflects the restored weights and orientations.
    public func applySplitState(_ states: [String: SplitState]) {
        guard currentMode == .bsp, root != nil, !states.isEmpty else { return }
        forEachInternalNode(root) { node in
            guard let leftmost = leftmostLeafWindowID(node.leftChild),
                  let rightmost = leftmostLeafWindowID(node.rightChild),
                  let state = states[SplitStateKey.make(left: leftmost, right: rightmost)] else { return }
            node.ratio = state.ratio
            node.splitType = state.orientation
        }
        let gap = config.gapSize / 2.0
        reflow(root, in: root!.rect, gap: gap)
    }

    private func forEachInternalNode(_ node: TreeNode?, _ body: (TreeNode) -> Void) {
        guard let node, !node.isLeaf else { return }
        forEachInternalNode(node.leftChild, body)
        body(node)
        forEachInternalNode(node.rightChild, body)
    }

    private func leftmostLeafWindowID(_ node: TreeNode?) -> String? {
        guard let node else { return nil }
        if let window = node.window { return window.id }
        return leftmostLeafWindowID(node.leftChild) ?? leftmostLeafWindowID(node.rightChild)
    }

    private func reflow(_ node: TreeNode?, in rect: Rect, gap: Double) {
        guard let node else { return }
        node.rect = rect
        if node.isLeaf {
            if var window = node.window {
                window.rect = rect.inset(by: gap)
                node.window = window
            }
            return
        }
        let dir = node.splitType ?? .vertical
        let ratio = node.ratio ?? 0.5
        if dir == .vertical {
            let split = rect.splitVertical(fraction: ratio)
            reflow(node.leftChild, in: split.left, gap: gap)
            reflow(node.rightChild, in: split.right, gap: gap)
        } else {
            let split = rect.splitHorizontal(fraction: ratio)
            reflow(node.leftChild, in: split.top, gap: gap)
            reflow(node.rightChild, in: split.bottom, gap: gap)
        }
    }

    public func getLayout() -> [(Window, Rect)] {
        var result: [(Window, Rect)] = []
        collectLeaves(root, result: &result)
        return result
    }

    /// (Re)build the display's tree for `mode` from the ordered window IDs,
    /// then pin windows to their leaf slots (`reassignLayoutOrder`). The tree
    /// is fully derived from the ordered list, so a re-tile rebuilds it the
    /// same way each time and window order continues to be preserved.
    public func applyPreset(_ mode: LayoutMode, orderedIDs: [String]) {
        currentMode = mode
        guard !orderedIDs.isEmpty else {
            root = nil
            return
        }
        let gap = config.gapSize / 2.0
        let usable = monitorRect.inset(by: config.outerGap)
        switch mode {
        case .bsp:
            root = nil
            for id in orderedIDs { addWindow(Window(id: id)) }
        case .masterStack:
            root = makeMasterStackTree(ids: orderedIDs, usable: usable)
        case .columns:
            root = makeColumnsTree(ids: orderedIDs, usable: usable)
        }
        if root == nil, let first = orderedIDs.first {
            var w = Window(id: first)
            w.rect = usable.inset(by: gap)
            root = TreeNode(rect: usable, window: w, isFocused: true)
        }
        reassignLayoutOrder(orderedIDs)
    }

    /// masterStack: master (first window) at `masterRatio` width on the left,
    /// the remainder as equal-height rows stacked in the right column.
    /// A single window fills the whole usable area (master only).
    private func makeMasterStackTree(ids: [String], usable: Rect) -> TreeNode? {
        guard let first = ids.first else { return nil }
        let rest = Array(ids.dropFirst())
        let masterWidth = rest.isEmpty ? usable.width : usable.width * config.masterRatio
        let masterRect = Rect(x: usable.x, y: usable.y, width: masterWidth, height: usable.height)
        let masterLeaf = TreeNode(rect: masterRect, window: Window(id: first), isFocused: true)
        guard !rest.isEmpty else { return masterLeaf }

        let stackRect = Rect(x: usable.x + masterWidth, y: usable.y, width: usable.width - masterWidth, height: usable.height)
        let rowHeight = stackRect.height / Double(rest.count)
        let rowLeaves: [TreeNode] = rest.enumerated().map { index, id in
            let r = Rect(x: stackRect.x, y: stackRect.y + rowHeight * Double(index), width: stackRect.width, height: rowHeight)
            return TreeNode(rect: r, window: Window(id: id), isFocused: false)
        }
        return combineBinary(rowLeaves, adding: masterLeaf, split: .vertical, whole: usable)
    }

    /// columns: every window as an equal-width, full-height column.
    private func makeColumnsTree(ids: [String], usable: Rect) -> TreeNode? {
        guard !ids.isEmpty else { return nil }
        let columnWidth = usable.width / Double(ids.count)
        let leaves: [TreeNode] = ids.enumerated().map { index, id in
            let r = Rect(x: usable.x + columnWidth * Double(index), y: usable.y, width: columnWidth, height: usable.height)
            return TreeNode(rect: r, window: Window(id: id), isFocused: index == 0)
        }
        return combineBinary(leaves, split: .vertical, whole: usable)
    }

    /// Fold `leaves` into a balanced binary tree using `whole` as every
    /// internal node's rect. `head` (if given) becomes the FIRST in-order leaf
    /// — it must be, because `reassignLayoutOrder` pins rank 0 to the first
    /// traversal leaf. Internal nodes are only used for traversal (focus
    /// search); leaf geometry is stored on the leaves themselves.
    private func combineBinary(_ leaves: [TreeNode], adding head: TreeNode? = nil, split: SplitType, whole: Rect) -> TreeNode {
        var nodes = leaves
        if let head { nodes = [head] + nodes }
        while nodes.count > 1 {
            var next: [TreeNode] = []
            var i = 0
            while i < nodes.count {
                let a = nodes[i]
                if i + 1 < nodes.count {
                    let b = nodes[i + 1]
                    next.append(TreeNode(rect: whole, leftChild: a, rightChild: b, splitType: split, isFocused: false))
                    i += 2
                } else {
                    next.append(a)
                    i += 1
                }
            }
            nodes = next
        }
        return nodes[0]
    }

    /// Reassigns leaf windows in in-order traversal to `orderedIDs`, preserving
    /// each leaf's geometry (its tile slot). This is what keeps windows in their
    /// slot across re-tiles: leaf geometry is order-invariant for a given window
    /// set, so assigning by rank pins each window to the same region.
    public func reassignLayoutOrder(_ orderedIDs: [String]) {
        guard !orderedIDs.isEmpty, root != nil else { return }
        let previousFocusedID = focusedWindowID
        var leaves: [TreeNode] = []
        collectLeafNodes(root, into: &leaves)
        let gap = config.gapSize / 2.0
        for (index, node) in leaves.enumerated() where index < orderedIDs.count {
            node.window = Window(id: orderedIDs[index], rect: node.rect.inset(by: gap))
        }
        // Focus lives on the leaf, not the window — restore it by id after renaming.
        if let previousFocusedID, orderedIDs.contains(previousFocusedID) {
            clearFocus(root)
            _ = setFocusByID(root, windowId: previousFocusedID)
        }
    }

    // MARK: - Cycle navigation

    @discardableResult
    public func cycleNext() -> Bool {
        let windows = getLayout()
        guard let currentID = focusedWindowID,
              let idx = windows.firstIndex(where: { $0.0.id == currentID }),
              windows.count > 1 else { return false }
        return focusWindow(id: windows[(idx + 1) % windows.count].0.id)
    }

    @discardableResult
    public func cyclePrev() -> Bool {
        let windows = getLayout()
        guard let currentID = focusedWindowID,
              let idx = windows.firstIndex(where: { $0.0.id == currentID }),
              windows.count > 1 else { return false }
        return focusWindow(id: windows[(idx - 1 + windows.count) % windows.count].0.id)
    }

    // MARK: - Focus navigation

    public var focusedWindowID: String? {
        guard let root else { return nil }
        return findFocusedLeaf(root).window?.id
    }

    @discardableResult
    public func focusLeft() -> Bool { focus(.left) }

    @discardableResult
    public func focusRight() -> Bool { focus(.right) }

    @discardableResult
    public func focusUp() -> Bool { focus(.up) }

    @discardableResult
    public func focusDown() -> Bool { focus(.down) }

    /// Move focus to the nearest window in `direction`. False at the edge.
    @discardableResult
    public func focus(_ direction: Direction) -> Bool {
        guard let currentID = focusedWindowID,
              let target = neighborID(of: currentID, direction: direction) else { return false }
        return focusWindow(id: target)
    }

    /// The nearest window in `direction` from the window `id`, or nil at the
    /// edge of the layout.
    ///
    /// A candidate lies wholly past the current window's centre line. Windows
    /// that overlap it on the other axis win over ones that do not; then the
    /// closest wins, then the one with the larger overlap.
    public func neighborID(of id: String, direction: Direction) -> String? {
        let windows = getLayout()
        guard let cur = windows.first(where: { $0.0.id == id })?.1 else { return nil }

        var best: (id: String, distance: Double, overlap: Double)?
        for (window, r) in windows where window.id != id {
            let distance: Double
            switch direction {
            case .left: distance = (cur.x + cur.width / 2) - (r.x + r.width)
            case .right: distance = r.x - (cur.x + cur.width / 2)
            case .up: distance = (cur.y + cur.height / 2) - (r.y + r.height)
            case .down: distance = r.y - (cur.y + cur.height / 2)
            }
            guard distance >= 0 else { continue }

            let overlap: Double
            switch direction {
            case .left, .right:
                overlap = max(0, min(cur.y + cur.height, r.y + r.height) - max(cur.y, r.y))
            case .up, .down:
                overlap = max(0, min(cur.x + cur.width, r.x + r.width) - max(cur.x, r.x))
            }

            guard let current = best else {
                best = (window.id, distance, overlap)
                continue
            }
            let isBetter: Bool
            if (overlap > 0) != (current.overlap > 0) {
                isBetter = overlap > 0
            } else if distance != current.distance {
                isBetter = distance < current.distance
            } else {
                isBetter = overlap > current.overlap
            }
            if isBetter { best = (window.id, distance, overlap) }
        }
        return best?.id
    }

    // MARK: - Rearranging

    /// Exchange the tiles of two windows. Tile geometry and split ratios stay
    /// where they are, and focus follows the window. Works in every layout mode.
    @discardableResult
    public func swapWindows(_ first: String, _ second: String) -> Bool {
        guard first != second,
              let a = findPathToLeaf(root, windowId: first)?.target,
              let b = findPathToLeaf(root, windowId: second)?.target else { return false }
        let gap = config.gapSize / 2.0
        a.window = Window(id: second, rect: a.rect.inset(by: gap))
        b.window = Window(id: first, rect: b.rect.inset(by: gap))
        swap(&a.isFocused, &b.isFocused)
        return true
    }

    /// Whether the window `id` is in this tree.
    public func contains(id: String) -> Bool {
        containsWindowID(root, windowId: id)
    }

    /// The window whose tile (gaps included) contains the point.
    public func windowID(atX x: Double, y: Double) -> String? {
        var leaves: [TreeNode] = []
        collectLeafNodes(root, into: &leaves)
        return leaves.first {
            x >= $0.rect.x && x < $0.rect.x + $0.rect.width
                && y >= $0.rect.y && y < $0.rect.y + $0.rect.height
        }?.window?.id
    }

    /// Give every window along a split axis an equal share, keeping each
    /// split's orientation. bsp only; false otherwise or with fewer than two
    /// windows.
    @discardableResult
    public func balance() -> Bool {
        guard currentMode == .bsp, let root, !root.isLeaf else { return false }
        forEachInternalNode(root) { node in
            guard let axis = node.splitType else { return }
            let first = Double(tileCount(node.leftChild, along: axis))
            let second = Double(tileCount(node.rightChild, along: axis))
            node.ratio = first / (first + second)
        }
        reflow(root, in: root.rect, gap: config.gapSize / 2.0)
        return true
    }

    /// How many tiles sit side by side along `axis` in this subtree.
    private func tileCount(_ node: TreeNode?, along axis: SplitType) -> Int {
        guard let node, !node.isLeaf else { return 1 }
        let first = tileCount(node.leftChild, along: axis)
        let second = tileCount(node.rightChild, along: axis)
        return node.splitType == axis ? first + second : max(first, second)
    }

    /// Move the splits bordering a window by how far the user dragged its edges
    /// (see `DragGesture.resize`). An edge on the screen border has no split
    /// and is ignored. bsp only; false when no split moved.
    @discardableResult
    public func moveEdges(of id: String, left: Double = 0, right: Double = 0,
                          top: Double = 0, bottom: Double = 0) -> Bool {
        guard currentMode == .bsp, let root else { return false }
        // The right/bottom edge belongs to the nearest split that has the window
        // on its first side; the left/top edge to one that has it on the second.
        let edges: [(delta: Double, axis: SplitType, windowIsFirst: Bool)] = [
            (left, .vertical, false), (right, .vertical, true),
            (top, .horizontal, false), (bottom, .horizontal, true),
        ]
        var changed = false
        for edge in edges where edge.delta != 0 {
            guard let node = nearestSplit(around: id, axis: edge.axis, windowIsFirst: edge.windowIsFirst) else { continue }
            let length = edge.axis == .vertical ? node.rect.width : node.rect.height
            guard length > 0 else { continue }
            let ratio = (node.ratio ?? 0.5) + edge.delta / length
            node.ratio = min(max(ratio, config.splitMinRatio), config.splitMaxRatio)
            changed = true
        }
        if changed { reflow(root, in: root.rect, gap: config.gapSize / 2.0) }
        return changed
    }

    /// Grow (or shrink, when negative) a window by `delta` points along one axis:
    /// `.vertical` splits set widths, `.horizontal` ones heights. Moves its
    /// right/bottom edge, or the opposite one when it touches the screen edge.
    /// bsp only.
    @discardableResult
    public func resizeWindow(_ id: String, axis: SplitType, by delta: Double) -> Bool {
        switch axis {
        case .vertical: moveEdges(of: id, right: delta) || moveEdges(of: id, left: -delta)
        case .horizontal: moveEdges(of: id, bottom: delta) || moveEdges(of: id, top: -delta)
        }
    }

    private func nearestSplit(around id: String, axis: SplitType, windowIsFirst: Bool) -> TreeNode? {
        var node = root
        var nearest: TreeNode?
        while let current = node, !current.isLeaf {
            let isFirst = containsWindowID(current.leftChild, windowId: id)
            guard isFirst || containsWindowID(current.rightChild, windowId: id) else { return nil }
            if current.splitType == axis, isFirst == windowIsFirst { nearest = current }
            node = isFirst ? current.leftChild : current.rightChild
        }
        return nearest
    }

    // MARK: - Internal

    public func findFocusedLeaf(_ node: TreeNode) -> TreeNode {
        guard !node.isLeaf else { return node }
        let candidate = findFocusedLeaf(node.leftChild!)
        if candidate.isFocused { return candidate }
        return findFocusedLeaf(node.rightChild!)
    }

    public func findLargestLeaf(_ node: TreeNode) -> TreeNode {
        guard !node.isLeaf else { return node }
        let left = findLargestLeaf(node.leftChild!)
        let right = findLargestLeaf(node.rightChild!)
        let leftArea = left.rect.width * left.rect.height
        let rightArea = right.rect.width * right.rect.height
        return leftArea >= rightArea ? left : right
    }

    private func findPathToLeaf(_ node: TreeNode?, windowId: String, parent: TreeNode? = nil) -> (target: TreeNode, parent: TreeNode?)? {
        guard let node else { return nil }
        if node.isLeaf {
            if node.window?.id == windowId {
                return (node, parent)
            }
            return nil
        }
        if let leftResult = findPathToLeaf(node.leftChild, windowId: windowId, parent: node) {
            return leftResult
        }
        return findPathToLeaf(node.rightChild, windowId: windowId, parent: node)
    }

    /// True when the subtree rooted at `node` (directly or transitively) holds
    /// the window `windowId`.
    private func containsWindowID(_ node: TreeNode?, windowId: String) -> Bool {
        guard let node else { return false }
        if node.isLeaf { return node.window?.id == windowId }
        return containsWindowID(node.leftChild, windowId: windowId)
            || containsWindowID(node.rightChild, windowId: windowId)
    }

    private func clearFocus(_ node: TreeNode?) {
        guard let node else { return }
        node.isFocused = false
        clearFocus(node.leftChild)
        clearFocus(node.rightChild)
    }

    @discardableResult
    private func setFocusByID(_ node: TreeNode?, windowId: String) -> Bool {
        guard let node else { return false }
        if node.isLeaf {
            if node.window?.id == windowId {
                node.isFocused = true
                return true
            }
            return false
        }
        if setFocusByID(node.leftChild, windowId: windowId) { return true }
        return setFocusByID(node.rightChild, windowId: windowId)
    }

    private func collectLeaves(_ node: TreeNode?, result: inout [(Window, Rect)]) {
        guard let node else { return }
        if node.isLeaf, let window = node.window, let winRect = window.rect {
            result.append((window, winRect))
            return
        }
        collectLeaves(node.leftChild, result: &result)
        collectLeaves(node.rightChild, result: &result)
    }

    private func collectLeafNodes(_ node: TreeNode?, into result: inout [TreeNode]) {
        guard let node else { return }
        if node.isLeaf {
            result.append(node)
            return
        }
        collectLeafNodes(node.leftChild, into: &result)
        collectLeafNodes(node.rightChild, into: &result)
    }
}
