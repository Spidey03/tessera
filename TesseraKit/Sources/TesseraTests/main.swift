import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import TesseraKit
import TesseraSystem
import TesseraUI

// MARK: - Test utilities

enum TestError: Error, CustomStringConvertible {
    case assertionFailed(String)
    var description: String {
        switch self {
        case .assertionFailed(let msg): "FAIL: \(msg)"
        }
    }
}

func assert(_ condition: Bool, _ message: String = "") throws {
    guard condition else { throw TestError.assertionFailed(message) }
}

func assertEqual<T: Equatable>(_ a: T, _ b: T, file: String = #file, line: Int = #line) throws {
    try assert(a == b, "Expected \(b), got \(a) (\(file):\(line))")
}

func assertNotEqual<T: Equatable>(_ a: T, _ b: T, file: String = #file, line: Int = #line) throws {
    try assert(a != b, "Expected not \(b), got \(a) (\(file):\(line))")
}

func assertNil<T>(_ a: T?, file: String = #file, line: Int = #line) throws {
    try assert(a == nil, "Expected nil, got \(String(describing: a)) (\(file):\(line))")
}

func assertEqual(_ a: Double, _ b: Double, accuracy: Double, file: String = #file, line: Int = #line) throws {
    try assert(abs(a - b) <= accuracy, "Expected \(b) +/- \(accuracy), got \(a) (\(file):\(line))")
}

func assertLessThan(_ a: Double, _ b: Double, file: String = #file, line: Int = #line) throws {
    try assert(a < b, "Expected \(a) < \(b) (\(file):\(line))")
}

// MARK: - Tests

func testAddFirstWindowFillsUsableArea() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    let layout = ws.getLayout()
    try assertEqual(layout.count, 1)
    try assertEqual(layout[0].0.id, "A")
    try assertEqual(layout[0].1.width, 1904)
    try assertEqual(layout[0].1.height, 1064)
}

func testSecondWindowSplitsVerticallyByDefault() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    let layout = ws.getLayout()
    try assertEqual(layout.count, 2)
    let aRect = layout.first { $0.0.id == "A" }!.1
    let bRect = layout.first { $0.0.id == "B" }!.1
    try assertLessThan(aRect.x, bRect.x)
}

func testThirdWindowSplitsHorizontalOnFocused() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.addWindow(Window(id: "C"))
    let layout = ws.getLayout()
    try assertEqual(layout.count, 3)
    let aRect = layout.first { $0.0.id == "A" }!.1
    let cRect = layout.first { $0.0.id == "C" }!.1
    try assertLessThan(aRect.y, cRect.y)
}

func testRemoveWindowGivesSurvivorTheWholeArea() throws {
    let monitor = Rect(x: 0, y: 0, width: 1920, height: 1080)
    let ws = Workspace(monitorRect: monitor)
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))

    ws.removeWindow(id: "B")

    let layout = ws.getLayout()
    try assertEqual(layout.count, 1)
    // The survivor must expand into the vacated half, landing on exactly the
    // rect a single-window workspace produces. Before the fix it kept the
    // 955px half it already had.
    let single = Workspace(monitorRect: monitor)
    single.addWindow(Window(id: "A"))
    try assertEqual(layout[0].1, single.getLayout()[0].1)
    try assertEqual(layout[0].1.width, 1904)
}

func testRemoveWindowReflowsCollapsedSubtree() throws {
    let monitor = Rect(x: 0, y: 0, width: 1920, height: 1080)
    let ws = Workspace(monitorRect: monitor)
    // Four windows lay out as a 2x2 grid, so B's parent is the right column and
    // its sibling D is a leaf. Removing B must hand D the whole column.
    for id in ["A", "B", "C", "D"] { ws.addWindow(Window(id: id)) }
    let dBefore = ws.getLayout().first { $0.0.id == "D" }!.1
    try assertEqual(dBefore.height, 528)

    ws.removeWindow(id: "B")

    let layout = ws.getLayout()
    try assertEqual(layout.count, 3)
    try assertEqual(Set(layout.map(\.0.id)), ["A", "C", "D"])
    // D absorbs the full column height instead of staying in its old half. This
    // is the stale-rect case: copying the survivor's stored rect left D stranded.
    try assertEqual(layout.first { $0.0.id == "D" }!.1.height, 1064)
    // The left column is untouched — it never lost a sibling.
    try assertEqual(layout.first { $0.0.id == "A" }!.1.height, 528)
    for (_, rect) in layout {
        try assert(rect.x + rect.width <= monitor.width, "rect \(rect) overflows the monitor width")
        try assert(rect.y + rect.height <= monitor.height, "rect \(rect) overflows the monitor height")
    }
}

// MARK: - Split state identity
//
// `captureSplitState` keys each node on its two outermost leaf window ids. The
// daemon remaps those to stable identities before they cross a tile boundary,
// so these cover the key format and its ability to survive ids changing.

func testRekeyDropsStatesNamingUnknownWindows() throws {
    // A state naming a window this pass cannot resolve must be dropped, not kept
    // under its old key: keeping it risks attaching a ratio captured for one pair
    // of windows to whatever node later reuses that key. The node then falls back
    // to its default 50/50.
    let states = [
        SplitStateKey.make(left: "0xA", right: "0xB"): SplitState(ratio: 0.7, orientation: .vertical),
        SplitStateKey.make(left: "0xGONE", right: "0xB"): SplitState(ratio: 0.3, orientation: .vertical),
        SplitStateKey.make(left: "0xA", right: "0xALSO_GONE"): SplitState(ratio: 0.9, orientation: .vertical),
    ]
    let out = SplitStateMapper.rekey(states, from: ["0xA", "0xB"], to: ["kitty|a", "kitty|b"])
    try assertEqual(out.count, 1)
    try assertEqual(out[SplitStateKey.make(left: "kitty|a", right: "kitty|b")]?.ratio, 0.7)
}

func testRekeyWithMismatchedCountsYieldsNothing() throws {
    // A partial mapping would silently mis-pair windows, so refuse outright.
    let states = [SplitStateKey.make(left: "0xA", right: "0xB"): SplitState(ratio: 0.7, orientation: .vertical)]
    try assertEqual(SplitStateMapper.rekey(states, from: ["0xA"], to: ["kitty|a", "kitty|b"]).count, 0)
    try assertEqual(SplitStateMapper.rekey(states, from: [], to: []).count, 0)
}

func testSplitStateKeyRoundTrips() throws {
    let key = SplitStateKey.make(left: "kitty|docs", right: "Safari|Apple")
    try assertEqual(SplitStateKey.parse(key)?.left, "kitty|docs")
    try assertEqual(SplitStateKey.parse(key)?.right, "Safari|Apple")
}

func testSplitStateKeySurvivesPipesInNames() throws {
    // App names and titles can contain the obvious separator, which is exactly
    // why the composite key needs one of its own.
    let key = SplitStateKey.make(left: "a|b|c", right: "d|e")
    let parts = SplitStateKey.parse(key)
    try assertEqual(parts?.left, "a|b|c")
    try assertEqual(parts?.right, "d|e")
}

func testSplitStateKeyRejectsForeignKeys() throws {
    // Legacy state.json keys were joined with "|". They must not parse into a
    // bogus pair — dropping them degrades to 50/50, which is the safe default.
    try assert(SplitStateKey.parse("0x0000007a5f2240f0|0x0000007a5f224270") == nil)
    try assert(SplitStateKey.parse("") == nil)
    try assert(SplitStateKey.parse("lonely") == nil)
}

/// Builds a `MacWindow` with only the fields identity depends on.
private func identityWindow(title: String, windowNumber: CGWindowID?) -> MacWindow {
    MacWindow(
        windowRef: AXUIElementCreateApplication(getpid()),
        appPID: getpid(),
        appName: "kitty",
        bundleID: nil,
        title: title,
        role: nil,
        subrole: nil,
        position: .zero,
        size: .zero,
        isFocused: false,
        isGloballyFocused: false,
        isMinimized: false,
        windowNumber: windowNumber
    )
}

func testSplitIdentityIgnoresTitle() throws {
    // Terminal and browser titles change between passes. Same window number, new
    // title must still produce the same split identity.
    let before = identityWindow(title: "~/Projects/tessera", windowNumber: 101)
    let after = identityWindow(title: "OC | Tessera BSP", windowNumber: 101)
    try assertEqual(before.splitIdentity, after.splitIdentity)
}

func testSplitIdentityKeepsSameTitledWindowsApart() throws {
    // Two "OC" windows in one app used to share the key "kitty|OC".
    let a = identityWindow(title: "OC", windowNumber: 101)
    let b = identityWindow(title: "OC", windowNumber: 102)
    try assert(a.splitIdentity != b.splitIdentity, "same-titled windows must not share an identity")
}

func testAmbiguousFallbackIdentitiesAreDropped() throws {
    // Without a window number the fallback is the title. Two windows sharing it
    // must be left out of the map, so their split states are dropped rather than
    // applied to whichever window was scanned first.
    let x = identityWindow(title: "OC", windowNumber: nil)
    let y = identityWindow(title: "OC", windowNumber: nil)
    let table = SplitStateMapper.unambiguousMap([(from: "0xX", to: x.splitIdentity), (from: "0xY", to: y.splitIdentity)])
    try assertEqual(table.count, 0)

    let states = [SplitStateKey.make(left: "0xX", right: "0xY"): SplitState(ratio: 0.7, orientation: .vertical)]
    try assertEqual(SplitStateMapper.rekey(states) { table[$0] }.count, 0)
}

func testUnambiguousMapKeepsUniqueIdentities() throws {
    let table = SplitStateMapper.unambiguousMap([(from: "0xA", to: "win:101"),
                                                 (from: "0xB", to: "win:102"),
                                                 (from: "0xC", to: "win:102")])
    try assertEqual(table["0xA"], "win:101")
    try assertEqual(table["0xB"], nil)
    try assertEqual(table["0xC"], nil)
}

func testSplitStateSurvivesTitleChangeAcrossPasses() throws {
    // Pass 1: windows 101/102 with pointer ids 0xAAA/0xBBB and titles "a"/"b".
    let monitor = Rect(x: 0, y: 0, width: 1920, height: 1080)
    let first = Workspace(monitorRect: monitor)
    first.applyPreset(.bsp, orderedIDs: ["0xAAA", "0xBBB"])
    first.focusWindow(id: "0xAAA")
    first.resizeSplit(delta: 0.2)
    let toIdentity = SplitStateMapper.unambiguousMap([(from: "0xAAA", to: "win:101"),
                                                      (from: "0xBBB", to: "win:102")])
    let carried = SplitStateMapper.rekey(first.captureSplitState()) { toIdentity[$0] }
    try assertEqual(carried.count, 1)

    // Pass 2: same window numbers, new pointers, and titles that have changed.
    // The identity table is built from window numbers, so titles play no part.
    let second = Workspace(monitorRect: monitor)
    second.applyPreset(.bsp, orderedIDs: ["0xZZZ", "0xYYY"])
    let toPointer = SplitStateMapper.unambiguousMap([(from: "win:101", to: "0xZZZ"),
                                                     (from: "win:102", to: "0xYYY")])
    second.applySplitState(SplitStateMapper.rekey(carried) { toPointer[$0] })
    try assertEqual(Int(second.getLayout().first { $0.0.id == "0xZZZ" }!.1.width.rounded()), 1330)
}

func testCapturedSplitStateSurvivesAFreshDiscoveryPass() throws {
    // The regression: real ids are AXUIElement pointers that change on every
    // discovery pass, so a state captured from one pass never matches the next.
    // Re-keying by stable identity is what keeps a resizeSplit alive.
    let first = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    first.applyPreset(.bsp, orderedIDs: ["0xAAA", "0xBBB"])
    first.focusWindow(id: "0xAAA")
    first.resizeSplit(delta: 0.2)
    let captured = first.captureSplitState()
    try assertEqual(captured.count, 1)
    try assertEqual(Array(captured.values)[0].ratio, 0.7)

    // Same windows, brand new ids — as a re-discovery would produce.
    let second = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    second.applyPreset(.bsp, orderedIDs: ["0xZZZ", "0xYYY"])

    // Raw ids do not line up, which is the bug.
    let raw = second.captureSplitState()
    try assert(Set(raw.keys).isDisjoint(with: Set(captured.keys)),
               "expected volatile ids not to collide across passes")

    // Re-keying both sides by stable identity is what makes them line up.
    let rekeyedOld = rekeySplitStates(captured, from: ["0xAAA", "0xBBB"], to: ["kitty|a", "kitty|b"])
    let rekeyedNew = rekeySplitStates(raw, from: ["0xZZZ", "0xYYY"], to: ["kitty|a", "kitty|b"])
    try assertEqual(Set(rekeyedOld.keys), Set(rekeyedNew.keys))
    try assertEqual(rekeyedOld[SplitStateKey.make(left: "kitty|a", right: "kitty|b")]?.ratio, 0.7)
}

func testResizeRatioSurvivesApplyThroughStableKeys() throws {
    // End to end through the real code path: capture under old ids, re-key to
    // stable identities, rebuild the tree with fresh ids, re-key back, apply.
    let monitor = Rect(x: 0, y: 0, width: 1920, height: 1080)
    let first = Workspace(monitorRect: monitor)
    first.applyPreset(.bsp, orderedIDs: ["0xAAA", "0xBBB"])
    first.focusWindow(id: "0xAAA")
    first.resizeSplit(delta: 0.2)
    let carried = rekeySplitStates(first.captureSplitState(),
                                   from: ["0xAAA", "0xBBB"],
                                   to: ["kitty|a", "kitty|b"])
    try assertEqual(carried.count, 1)

    // A re-tile rediscovers the same two windows under new ids.
    let second = Workspace(monitorRect: monitor)
    second.applyPreset(.bsp, orderedIDs: ["0xZZZ", "0xYYY"])

    // Applied without translating back, the stable keys name nothing in this
    // tree and the resize is silently dropped.
    second.applySplitState(carried)
    try assertEqual(Int(second.getLayout().first { $0.0.id == "0xZZZ" }!.1.width.rounded()), 948)

    // The daemon's actual step: re-key the stable identities onto this pass's ids.
    second.applySplitState(rekeySplitStates(carried,
                                            from: ["kitty|a", "kitty|b"],
                                            to: ["0xZZZ", "0xYYY"]))
    try assertEqual(Int(second.getLayout().first { $0.0.id == "0xZZZ" }!.1.width.rounded()), 1330)
}

// Stand-in for the mapper-side re-keying the daemon performs, expressed against
// plain id lists so the identity logic is testable without live AX.
private func rekeySplitStates(
    _ states: [String: SplitState],
    from oldIDs: [String],
    to stable: [String]
) -> [String: SplitState] {
    return SplitStateMapper.rekey(states, from: oldIDs, to: stable)
}

func testFocusStaysOnExistingWindow() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080),
                       config: TesseraConfig(newWindowFocus: false))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    let focused = ws.findFocusedLeaf(ws.root!)
    try assertEqual(focused.window?.id, "A")
}

func testNewWindowCanGetFocus() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080),
                       config: TesseraConfig(newWindowFocus: true))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    let focused = ws.findFocusedLeaf(ws.root!)
    try assertEqual(focused.window?.id, "B")
}

func testRemoveWindowCollapsesTree() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    let removed = ws.removeWindow(id: "B")
    try assertEqual(removed?.id, "B")
    try assertEqual(ws.getLayout().count, 1)
    try assertEqual(ws.getLayout()[0].0.id, "A")
}

func testRemoveFocusedWindowCollapsesAndRefocuses() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "B")
    ws.removeWindow(id: "B")
    let focused = ws.findFocusedLeaf(ws.root!)
    try assertEqual(focused.window?.id, "A")
}

func testFocusWindowByID() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "B")
    let focused = ws.findFocusedLeaf(ws.root!)
    try assertEqual(focused.window?.id, "B")
}

func testFocusNonexistentWindowReturnsFalse() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    let result = ws.focusWindow(id: "NONEXISTENT")
    try assertEqual(result, false)
}

func testRemovingLastWindowEmptiesWorkspace() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.removeWindow(id: "A")
    try assertNil(ws.root)
    try assert(ws.getLayout().isEmpty)
}

func testRemoveFromEmptyWorkspaceReturnsNil() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    let result = ws.removeWindow(id: "NONEXISTENT")
    try assertNil(result)
}

func testRemoveMiddleWindowFromThree() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.addWindow(Window(id: "C"))
    ws.removeWindow(id: "B")
    let layout = ws.getLayout()
    try assertEqual(layout.count, 2)
    let ids = layout.map { $0.0.id }.sorted()
    try assertEqual(ids, ["A", "C"])
}

func testDeeplyNestedTreeSevenWindows() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    for i in 0..<7 {
        ws.addWindow(Window(id: String(UnicodeScalar(65 + i)!)))
    }
    let layout = ws.getLayout()
    try assertEqual(layout.count, 7)
    for (_, r) in layout {
        try assert(r.x >= 0)
        try assert(r.y >= 0)
        try assert(r.x + r.width <= 1920)
        try assert(r.y + r.height <= 1080)
    }
}

func testAddRemoveCyclePreservesCorrectness() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.removeWindow(id: "B")
    ws.addWindow(Window(id: "C"))
    ws.removeWindow(id: "A")
    ws.addWindow(Window(id: "D"))
    let layout = ws.getLayout()
    try assertEqual(layout.count, 2)
    let ids = layout.map { $0.0.id }.sorted()
    try assertEqual(ids, ["C", "D"])
}

func testLargeMonitorRect() throws {
    let config = TesseraConfig(gapSize: 16, outerGap: 32)
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 7680, height: 4320), config: config)
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.addWindow(Window(id: "C"))
    try assertEqual(ws.getLayout().count, 3)
}

func testTotalAreaInvariantNoGaps() throws {
    let config = TesseraConfig(gapSize: 0, outerGap: 0)
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080), config: config)
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.addWindow(Window(id: "C"))
    let totalArea = ws.getLayout().reduce(0.0) { $0 + $1.1.width * $1.1.height }
    try assertEqual(totalArea, 1920.0 * 1080.0)
}

// MARK: - Focus navigation

func testFocusedWindowIDOnEmptyWorkspace() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    try assertNil(ws.focusedWindowID)
}

func testFocusedWindowIDAfterAdd() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    try assertEqual(ws.focusedWindowID, "A")
}

func testFocusedWindowIDAfterFocusRight() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    // Order: A (focused), B
    ws.focusRight()
    try assertEqual(ws.focusedWindowID, "B")
}

func testFocusedWindowIDAfterFocusLeft() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusRight()
    ws.focusLeft()
    try assertEqual(ws.focusedWindowID, "A")
}

func testFocusLeftAtEdgeReturnsFalse() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    // A is the only window — already at leftmost
    let result = ws.focusLeft()
    try assertEqual(result, false)
    try assertEqual(ws.focusedWindowID, "A")
}

func testFocusRightAtEdgeReturnsFalse() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusRight()
    // B is the rightmost
    let result = ws.focusRight()
    try assertEqual(result, false)
    try assertEqual(ws.focusedWindowID, "B")
}

func testFocusRightMovesToRightmostWindow() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.addWindow(Window(id: "C"))
    // Layout: A (top-left, focused), C (bottom-left), B (right)
    // Spatial: A→focusRight→B (B is to the right of A)
    ws.focusRight()
    try assertEqual(ws.focusedWindowID, "B")
    let last = ws.focusRight()
    try assertEqual(last, false)
    try assertEqual(ws.focusedWindowID, "B")
}

func testFocusLeftMovesToLeftmostWindow() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.addWindow(Window(id: "C"))
    // Layout: A (top-left), C (bottom-left), B (right, focused)
    // Spatial: B→focusLeft→A (A and C are equally left, A wins as first-encountered)
    ws.focusRight() // A → B
    try assertEqual(ws.focusedWindowID, "B")
    ws.focusLeft()  // B → A
    try assertEqual(ws.focusedWindowID, "A")
    let last = ws.focusLeft()
    try assertEqual(last, false)
    try assertEqual(ws.focusedWindowID, "A")
}

func testFocusRightAfterRemoveReturnsFalseWhenStacked() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.addWindow(Window(id: "C"))
    // Layout: A (top-left, focused), C (bottom-left), B (right)
    ws.removeWindow(id: "B")
    // Now only A and C remain, stacked vertically (same column)
    try assertEqual(ws.focusedWindowID, "A")
    // No window is to the right of A
    let result = ws.focusRight()
    try assertEqual(result, false)
    try assertEqual(ws.focusedWindowID, "A")
}

func testFocusLeftOnEmptyWorkspaceReturnsFalse() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    let result = ws.focusLeft()
    try assertEqual(result, false)
}

func testFocusRightOnEmptyWorkspaceReturnsFalse() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    let result = ws.focusRight()
    try assertEqual(result, false)
}

// MARK: - KeyBinding (pure logic, no AX dependency)

func testKeyBindingTileMatchesCorrectly() throws {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true)!
    event.flags = [.maskCommand, .maskAlternate]
    let binding = KeyBinding(keyCode: 36, flags: [.maskCommand, .maskAlternate], action: "tile")
    try assert(binding.matches(event: event))
}

func testKeyBindingWrongKeyCodeDoesNotMatch() throws {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 4, keyDown: true)!
    event.flags = [.maskCommand, .maskAlternate]
    let binding = KeyBinding(keyCode: 36, flags: [.maskCommand, .maskAlternate], action: "tile")
    try assert(!binding.matches(event: event))
}

func testKeyBindingMissingFlagsDoesNotMatch() throws {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true)!
    event.flags = [.maskCommand] // missing alternate
    let binding = KeyBinding(keyCode: 36, flags: [.maskCommand, .maskAlternate], action: "tile")
    try assert(!binding.matches(event: event))
}

func testKeyBindingExtraFlagsStillMatches() throws {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true)!
    event.flags = [.maskCommand, .maskAlternate, .maskNonCoalesced, .maskAlphaShift]
    let binding = KeyBinding(keyCode: 36, flags: [.maskCommand, .maskAlternate], action: "tile")
    try assert(binding.matches(event: event))
}

func testKeyBindingModifiersMatchExactly() throws {
    // ⌘⌥H (focus) and ⌘⌥⇧H (swap) are different hotkeys.
    let focus = KeyBinding(keyCode: 4, flags: [.maskCommand, .maskAlternate], action: "focusLeft")
    let swap = KeyBinding(keyCode: 4, flags: [.maskCommand, .maskAlternate, .maskShift], action: "swapLeft")
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 4, keyDown: true)!
    event.flags = [.maskCommand, .maskAlternate, .maskShift]
    try assert(swap.matches(event: event))
    try assert(!focus.matches(event: event), "an extra Shift must not trigger the plain combo")
    // Arrow keys always carry fn + numeric pad.
    let arrow = CGEvent(keyboardEventSource: nil, virtualKey: 125, keyDown: true)!
    arrow.flags = [.maskCommand, .maskAlternate, .maskSecondaryFn, .maskNumericPad]
    try assert(KeyBinding(keyCode: 125, flags: [.maskCommand, .maskAlternate], action: "cycleNext").matches(event: arrow))
}

func testKeyBindingEmptyFlagsNeverMatch() throws {
    // Regression: an empty flag set is a subset of every event, so a binding
    // with no modifiers must never match — otherwise the bare key is swallowed
    // globally (issue: 'c' not typing while the daemon runs).
    let binding = KeyBinding(keyCode: 8, flags: [], action: "tile") // 'c', no modifiers
    let plain = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true)!
    plain.flags = []
    let combined = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true)!
    combined.flags = [.maskCommand, .maskAlternate]
    let deviceFlags = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true)!
    deviceFlags.flags = [.maskNonCoalesced, .maskAlphaShift]
    try assert(!binding.matches(event: plain))
    try assert(!binding.matches(event: combined))
    try assert(!binding.matches(event: deviceFlags))
}

// MARK: - Fullscreen binding

func testKeyBindingFullscreenMatches() throws {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 3, keyDown: true)!
    event.flags = [.maskCommand, .maskAlternate]
    let binding = KeyBinding(keyCode: 3, flags: [.maskCommand, .maskAlternate], action: "fullscreen")
    try assert(binding.matches(event: event))
}

func testKeyBindingFullscreenWrongKeyCode() throws {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true)!  // Return, not F
    event.flags = [.maskCommand, .maskAlternate]
    let binding = KeyBinding(keyCode: 3, flags: [.maskCommand, .maskAlternate], action: "fullscreen")
    try assert(!binding.matches(event: event))
}

func testKeyBindingFullscreenMissingFlags() throws {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 3, keyDown: true)!
    event.flags = [.maskCommand]  // missing alternate
    let binding = KeyBinding(keyCode: 3, flags: [.maskCommand, .maskAlternate], action: "fullscreen")
    try assert(!binding.matches(event: event))
}

// MARK: - ScreenManager (pure logic, no live NSScreen dependency)

func makeDisplay(id: UInt32, x: Double, y: Double, w: Double, h: Double, menuBar: Double = 50, mainTop: Double = 1080) -> DisplayInfo {
    let frame = CGRect(x: x, y: y, width: w, height: h)
    let visible = CGRect(x: x, y: y + menuBar, width: w, height: h - menuBar)
    return DisplayInfo(
        id: id,
        name: "Display \(id)",
        frame: frame,
        visibleFrame: visible,
        fullRect: ScreenManager.rect(from: frame, visible: frame, mainDisplayTop: mainTop),
        rect: ScreenManager.rect(from: frame, visible: visible, mainDisplayTop: mainTop)
    )
}

func testScreenManagerRectConversionMainDisplay() throws {
    let rect = ScreenManager.rect(from: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                  visible: CGRect(x: 0, y: 50, width: 1920, height: 1030),
                                  mainDisplayTop: 1080)
    try assertEqual(rect.x, 0)
    try assertEqual(rect.y, 0)
    try assertEqual(rect.width, 1920)
    try assertEqual(rect.height, 1030)
}

func testScreenManagerRectConversionDisplayAbove() throws {
    // Display stacked above the main one: bottom-left frame origin y = 1080
    let rect = ScreenManager.rect(from: CGRect(x: 0, y: 1080, width: 1920, height: 1080),
                                  visible: CGRect(x: 0, y: 1113, width: 1920, height: 1047),
                                  mainDisplayTop: 1080)
    // y = 1080 - (1113 + 1047) = -1080 → visible top edge in AX space
    try assertEqual(rect.x, 0)
    try assertEqual(rect.y, -1080)
    try assertEqual(rect.width, 1920)
    try assertEqual(rect.height, 1047)
}

func testScreenManagerRectConversionDisplayAboveMisalignedHeights() throws {
    // Regression: main display 1512x982, secondary mounted above at y=982 with a
    // DIFFERENT height (1080). The AX top of the secondary must be anchored to the
    // main display's top edge (982), not its own frame height (old bug: -982).
    let rect = ScreenManager.rect(from: CGRect(x: 0, y: 982, width: 1920, height: 1080),
                                  visible: CGRect(x: 0, y: 982, width: 1920, height: 1080),
                                  mainDisplayTop: 982)
    try assertEqual(rect.x, 0)
    try assertEqual(rect.y, -1080)
    try assertEqual(rect.width, 1920)
    try assertEqual(rect.height, 1080)
}

func testScreenManagerRectConversionDisplayRight() throws {
    // Bottom-aligned secondary: its top edge sits 280pt below the main display's top
    let rect = ScreenManager.rect(from: CGRect(x: 1920, y: 0, width: 1280, height: 800),
                                  visible: CGRect(x: 1920, y: 50, width: 1280, height: 750),
                                  mainDisplayTop: 1080)
    try assertEqual(rect.x, 1920)
    try assertEqual(rect.y, 280)
    try assertEqual(rect.width, 1280)
    try assertEqual(rect.height, 750)
}

func testDisplayContainingPoint() throws {
    let displays = [
        makeDisplay(id: 1, x: 0, y: 0, w: 1920, h: 1080),
        makeDisplay(id: 2, x: 1920, y: 0, w: 1280, h: 800),
    ]
    let onMain = ScreenManager.display(containing: CGPoint(x: 100, y: 100), in: displays)
    try assertEqual(onMain?.id, 1)
    // Secondary's AX visible rect starts at y=280 (bottom-aligned, shorter)
    let onSecondary = ScreenManager.display(containing: CGPoint(x: 2000, y: 500), in: displays)
    try assertEqual(onSecondary?.id, 2)
    // Physically between the two displays (above secondary's top edge, past main's right edge)
    let inGap = ScreenManager.display(containing: CGPoint(x: 2000, y: 100), in: displays)
    try assertNil(inGap)
}

func testDisplayContainingWindowCenter() throws {
    let displays = [
        makeDisplay(id: 1, x: 0, y: 0, w: 1920, h: 1080),
        makeDisplay(id: 2, x: 1920, y: 0, w: 1280, h: 800),
    ]
    // Window straddling both displays — center (1700+200=1900) on main
    let straddle = CGRect(x: 1700, y: 100, width: 400, height: 400)
    let display = ScreenManager.display(containing: straddle, in: displays)
    try assertEqual(display?.id, 1)
    // Window fully on secondary
    let onRight = CGRect(x: 2000, y: 200, width: 400, height: 300)
    try assertEqual(ScreenManager.display(containing: onRight, in: displays)?.id, 2)
}

func testDisplayContainingOffScreenReturnsNil() throws {
    let displays = [makeDisplay(id: 1, x: 0, y: 0, w: 1920, h: 1080)]
    let offScreen = ScreenManager.display(containing: CGPoint(x: 5000, y: 5000), in: displays)
    try assertNil(offScreen)
}

func testDesktopWallpaperDetection() throws {
    let displays = [
        makeDisplay(id: 1, x: 0, y: 0, w: 1920, h: 1080),
        makeDisplay(id: 2, x: 1920, y: 0, w: 1280, h: 800),
    ]
    // Main wallpaper at origin
    try assert(ScreenManager.isDesktopWallpaper(title: "", position: CGPoint(x: 0, y: 0),
                                                size: CGSize(width: 1920, height: 1080), in: displays))
    // Secondary wallpaper at its corrected AX origin (280pt below main's top, bottom-aligned)
    try assert(ScreenManager.isDesktopWallpaper(title: "", position: CGPoint(x: 1920, y: 280),
                                                size: CGSize(width: 1280, height: 800), in: displays))
    // A real window with a title is never a wallpaper
    try assert(!ScreenManager.isDesktopWallpaper(title: "Terminal", position: CGPoint(x: 0, y: 0),
                                                 size: CGSize(width: 1920, height: 1080), in: displays))
    // Wrong size is not a wallpaper
    try assert(!ScreenManager.isDesktopWallpaper(title: "", position: CGPoint(x: 0, y: 0),
                                                 size: CGSize(width: 100, height: 100), in: displays))
}

func testDesktopWallpaperSpansMultipleDisplays() throws {
    // Real-world regression: main 1512x982 (menu bar 33), HP 1920x1080 mounted above.
    // The Finder desktop window reports a frame spanning BOTH displays
    // (1920x2062 at -209,-1080) — it must still be recognized as wallpaper.
    let displays = [
        makeDisplay(id: 1, x: 0, y: 0, w: 1512, h: 982, menuBar: 33, mainTop: 982),
        makeDisplay(id: 3, x: -209, y: 982, w: 1920, h: 1080, menuBar: 0, mainTop: 982),
    ]
    let spanning = ScreenManager.isDesktopWallpaper(title: "", position: CGPoint(x: -209, y: -1080),
                                                    size: CGSize(width: 1920, height: 2062), in: displays)
    try assert(spanning)
    // A genuine window overlapping the boundary is NOT wallpaper
    let realWindow = ScreenManager.isDesktopWallpaper(title: "", position: CGPoint(x: -209, y: -500),
                                                      size: CGSize(width: 955, height: 535), in: displays)
    try assert(!realWindow)
}

// MARK: - Split direction toggle

func testToggleSplitVerticalToHorizontal() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "B")
    try assertEqual(ws.toggleSplitDirection(), true)
    let layout = ws.getLayout()
    let aRect = layout.first { $0.0.id == "A" }!.1
    let bRect = layout.first { $0.0.id == "B" }!.1
    try assertEqual(aRect.x, bRect.x)      // stacked → same left edge
    try assertLessThan(aRect.y, bRect.y)   // A on top, B below
    try assertEqual(aRect.width, 1904)     // full usable width
    try assertEqual(aRect.height, 528)     // half height minus gaps
}

func testToggleSplitRoundTrip() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "B")
    ws.toggleSplitDirection()
    ws.toggleSplitDirection()
    let layout = ws.getLayout()
    let aRect = layout.first { $0.0.id == "A" }!.1
    let bRect = layout.first { $0.0.id == "B" }!.1
    try assertEqual(aRect.y, bRect.y)
    try assertLessThan(aRect.x, bRect.x)
    try assertEqual(aRect, Rect(x: 8, y: 8, width: 948, height: 1064))
    try assertEqual(bRect, Rect(x: 964, y: 8, width: 948, height: 1064))
}

func testToggleSplitSingleWindowReturnsFalse() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    try assertEqual(ws.toggleSplitDirection(), false)
    try assertEqual(ws.getLayout().count, 1)
}

func testToggleSplitNestedOnlyAffectsFocusedSplit() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.addWindow(Window(id: "C"))
    ws.focusWindow(id: "C")
    try assertEqual(ws.toggleSplitDirection(), true)
    let layout = ws.getLayout()
    let aRect = layout.first { $0.0.id == "A" }!.1
    let bRect = layout.first { $0.0.id == "B" }!.1
    let cRect = layout.first { $0.0.id == "C" }!.1
    // A and C are now side-by-side inside the left half
    try assertEqual(aRect.y, cRect.y)
    try assertLessThan(aRect.x, cRect.x)
    // B stays untouched in the right half
    try assertEqual(bRect, Rect(x: 964, y: 8, width: 948, height: 1064))
}

func testToggleSplitPreservesGapInset() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "B")
    ws.toggleSplitDirection()
    for (_, rect) in ws.getLayout() {
        // outerGap 4 + gapSize/2 4 → 8px from the monitor edge
        try assertEqual(rect.x, 8)
        try assertEqual(rect.height, 528)
    }
}

// MARK: - Resize split (weights)

func testResizeSplitSingleWindowReturnsFalse() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    try assertEqual(ws.resizeSplit(delta: 0.10), false)
    try assertEqual(ws.getLayout().count, 1)
}

func testResizeSplitGrowsFocusedRightChild() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "B")
    // Positive delta grows the FOCUSED side (B, the right child) → A's share 0.6→0.4
    ws.resizeSplit(delta: 0.10)
    let layout = ws.getLayout()
    let aRect = layout.first { $0.0.id == "A" }!.1
    let bRect = layout.first { $0.0.id == "B" }!.1
    try assertEqual(Int(aRect.width.rounded()), 757) // 1912*0.4 - 8
    try assertEqual(Int(bRect.width.rounded()), 1139) // 1912*0.6 - 8
    try assertLessThan(aRect.width, bRect.width)
}

func testResizeSplitShrinksFocusedRightChild() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "B")
    ws.resizeSplit(delta: -0.10)
    let layout = ws.getLayout()
    let aRect = layout.first { $0.0.id == "A" }!.1
    let bRect = layout.first { $0.0.id == "B" }!.1
    try assertEqual(Int(aRect.width.rounded()), 1139) // A took 0.6
    try assertEqual(Int(bRect.width.rounded()), 757)
    try assertLessThan(bRect.width, aRect.width)
}

func testResizeSplitRoundTripRestoresEqualSplit() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "B")
    ws.resizeSplit(delta: 0.10)
    ws.resizeSplit(delta: -0.10)
    let layout = ws.getLayout()
    let aRect = layout.first { $0.0.id == "A" }!.1
    let bRect = layout.first { $0.0.id == "B" }!.1
    try assertEqual(aRect.width, bRect.width)
    try assertEqual(Int(aRect.width.rounded()), 948)
}

func testResizeSplitClampsToMinMax() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "A")
    // Focus is on A (left child). Grow A hard → clamps at splitMaxRatio 0.8.
    for _ in 0..<10 { ws.resizeSplit(delta: 0.10) }
    var layout = ws.getLayout()
    var aRect = layout.first { $0.0.id == "A" }!.1
    try assertEqual(Int(aRect.width.rounded()), 1522) // 1912*0.8 - 8
    // Shrink A hard → clamps at splitMinRatio 0.2.
    for _ in 0..<10 { ws.resizeSplit(delta: -0.10) }
    layout = ws.getLayout()
    aRect = layout.first { $0.0.id == "A" }!.1
    try assertEqual(Int(aRect.width.rounded()), 374) // 1912*0.2 - 8
}

func testResizeSplitRatioSurvivesToggleDirection() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "B")
    ws.resizeSplit(delta: 0.10) // ratio → 0.4 (A side)
    ws.toggleSplitDirection()   // vertical → horizontal, ratio kept
    let layout = ws.getLayout()
    let aRect = layout.first { $0.0.id == "A" }!.1
    let bRect = layout.first { $0.0.id == "B" }!.1
    // A now holds 40% of the height (was the left child, still first child).
    try assertEqual(Int(aRect.height.rounded()), 421) // 1072*0.4 - 8
    try assertEqual(Int(bRect.height.rounded()), 635) // 1072*0.6 - 8
}

// MARK: - WindowOrdering (slot preservation)

func testWindowOrderingPreservesPreviousOrder() throws {
    let current = ["A", "B", "C", "D"]
    let ordered = WindowOrdering.reorder(current, previousKeyOrder: ["C", "A"], matchingKey: { $0 }, sortNew: { $0 < $1 })
    try assertEqual(ordered, ["C", "A", "B", "D"])
}

func testWindowOrderingSortsEverythingWhenNoPreviousOrder() throws {
    let current = ["D", "B", "C", "A"]
    let ordered = WindowOrdering.reorder(current, previousKeyOrder: [], matchingKey: { $0 }, sortNew: { $0 < $1 })
    try assertEqual(ordered, ["A", "B", "C", "D"])
}

func testWindowOrderingDropsRemovedWindowsFromPreviousOrder() throws {
    let current = ["A", "C", "D"]
    let ordered = WindowOrdering.reorder(current, previousKeyOrder: ["D", "B", "A"], matchingKey: { $0 }, sortNew: { $0 < $1 })
    // "D" and "A" survive from the previous order; "B" is gone; "C" is new → tail
    try assertEqual(ordered, ["D", "A", "C"])
}

func testWindowOrderingMatchesEachItemOnce() throws {
    let current = ["X", "X", "Y"]
    let ordered = WindowOrdering.reorder(current, previousKeyOrder: ["X"], matchingKey: { $0 }, sortNew: { $0 < $1 })
    // The first "X" keeps its previous rank; the second is a new window → tail
    try assertEqual(ordered, ["X", "X", "Y"])
}

// MARK: - Slot preservation (reassignLayoutOrder)

func testRebuildWithSameSetKeepsIdenticalSlots() throws {
    let ws1 = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    for id in ["A", "B", "C", "D"] { ws1.addWindow(Window(id: id)) }
    let layout1 = ws1.getLayout()

    // Rebuild with a scrambled insertion order, then restore the previous ranks
    let ws2 = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    for id in ["D", "C", "B", "A"] { ws2.addWindow(Window(id: id)) }
    ws2.reassignLayoutOrder(layout1.map { $0.0.id })

    let layout2 = ws2.getLayout()
    try assertEqual(layout2.map { $0.0.id }, layout1.map { $0.0.id })
    for ((w1, r1), (w2, r2)) in zip(layout1, layout2) {
        try assertEqual(w1.id, w2.id)
        try assertEqual(r1, r2)
    }
}

func testNewWindowTakesTailSlot() throws {
    let ws1 = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    for id in ["A", "B", "C"] { ws1.addWindow(Window(id: id)) }
    let previousOrder = ws1.getLayout().map { $0.0.id }

    // Rebuild with the same windows plus a new window "D" appended at the tail
    let ws2 = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    for id in previousOrder + ["D"] { ws2.addWindow(Window(id: id)) }
    ws2.reassignLayoutOrder(previousOrder + ["D"])

    // Existing windows keep their slots; D lands in the last one
    try assertEqual(ws2.getLayout().map { $0.0.id }, previousOrder + ["D"])
}

func testStickyWindowKeepsLeftmostSlotDespiteDiscoveryOrder() throws {
    let ws1 = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    for id in ["B", "A", "C"] { ws1.addWindow(Window(id: id)) }
    let previousOrder = ws1.getLayout().map { $0.0.id }
    try assertEqual(previousOrder.first, "B")

    // Discovery now returns windows scrambled; the previous ranks keep B in slot 0
    let ws2 = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    for id in ["A", "C", "B"] { ws2.addWindow(Window(id: id)) }
    ws2.reassignLayoutOrder(previousOrder)

    let result = ws2.getLayout().map { $0.0.id }
    try assertEqual(result.first, "B")
    try assertEqual(result, previousOrder)
}

func testReassignLayoutOrderKeepsFocus() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.addWindow(Window(id: "A"))
    ws.addWindow(Window(id: "B"))
    ws.focusWindow(id: "B")
    ws.reassignLayoutOrder(["B", "A"])
    try assertEqual(ws.focusedWindowID, "B")
    try assertEqual(ws.getLayout().map { $0.0.id }, ["B", "A"])
}

func testAppTilingRuleDecodesSticky() throws {
    let decoder = JSONDecoder()
    let rule = try decoder.decode(AppTilingRule.self, from: Data("\"sticky\"".utf8))
    try assertEqual(rule, .sticky)
    try assertEqual(rule.excludesFromLayout, false)
}

func testAppTilingRuleDecodesFromConfigDict() throws {
    let decoder = JSONDecoder()
    let data = Data(#"{"com.spotify.client": "float", "com.apple.Notes": "sticky", "com.apple.Safari": "normal"}"#.utf8)
    let rules = try decoder.decode([String: AppTilingRule].self, from: data)
    try assertEqual(rules["com.spotify.client"], .float)
    try assertEqual(rules["com.apple.Notes"], .sticky)
    try assertEqual(rules["com.apple.Safari"], .normal)
    try assertEqual(rules["com.apple.Notes"]?.excludesFromLayout, false)
}

// MARK: - WindowFilter (Spaces and native fullscreen)

func testWindowFilterOnScreenWhenListed() throws {
    try assertEqual(WindowFilter.isOnScreen(windowNumber: 7, onScreenIDs: [3, 7]), true)
}

func testWindowFilterOffScreenWhenNotListed() throws {
    // A window on another Space, or of a hidden app, is absent from the list.
    try assertEqual(WindowFilter.isOnScreen(windowNumber: 9, onScreenIDs: [3, 7]), false)
}

func testWindowFilterOnScreenWhenUnknown() throws {
    // A failed query or a missing window number must not stop tiling.
    try assertEqual(WindowFilter.isOnScreen(windowNumber: nil, onScreenIDs: [3]), true)
    try assertEqual(WindowFilter.isOnScreen(windowNumber: 9, onScreenIDs: nil), true)
}

func testWindowFilterExcludesNativeFullscreen() throws {
    try assertEqual(WindowFilter.isOnCurrentSpace(isFullScreen: true, isOnScreen: true), false)
}

func testWindowFilterExcludesOffScreenWindow() throws {
    try assertEqual(WindowFilter.isOnCurrentSpace(isFullScreen: false, isOnScreen: false), false)
}

func testWindowFilterKeepsVisibleWindow() throws {
    try assertEqual(WindowFilter.isOnCurrentSpace(isFullScreen: false, isOnScreen: true), true)
}

func testMacWindowDefaultsToVisibleNonFullscreen() throws {
    // Existing callers that do not pass the new fields keep today's behavior.
    let win = identityWindow(title: "t", windowNumber: 1)
    try assertEqual(win.isFullScreen, false)
    try assertEqual(win.isOnScreen, true)
}

// MARK: - WindowFilter (role/subrole classification)

func testWindowFilterStandardWindowPasses() throws {
    let result = WindowFilter.isTileable(
        role: "AXWindow",
        subrole: "AXStandardWindow",
        size: CGSize(width: 800, height: 600),
        excludedSubroles: AXSubrole.excludedDefaults
    )
    try assertEqual(result, true)
}

func testWindowFilterRejectsNonWindowRole() throws {
    let result = WindowFilter.isTileable(
        role: "AXMenu",
        subrole: nil,
        size: CGSize(width: 800, height: 600),
        excludedSubroles: AXSubrole.excludedDefaults
    )
    try assertEqual(result, false)
}

func testWindowFilterRejectsNilRole() throws {
    let result = WindowFilter.isTileable(
        role: nil,
        subrole: "AXStandardWindow",
        size: CGSize(width: 800, height: 600),
        excludedSubroles: AXSubrole.excludedDefaults
    )
    try assertEqual(result, false)
}

func testWindowFilterNilSubroleAccepted() throws {
    let result = WindowFilter.isTileable(
        role: "AXWindow",
        subrole: nil,
        size: CGSize(width: 800, height: 600),
        excludedSubroles: AXSubrole.excludedDefaults
    )
    try assertEqual(result, true)
}

func testWindowFilterRejectsEachDefaultExcludedSubrole() throws {
    for subrole in AXSubrole.excludedDefaults {
        let result = WindowFilter.isTileable(
            role: "AXWindow",
            subrole: subrole,
            size: CGSize(width: 800, height: 600),
            excludedSubroles: AXSubrole.excludedDefaults
        )
        try assert(!result, "expected \(subrole) to be excluded")
    }
}

func testWindowFilterConfigOverrideReplacesDefaults() throws {
    let overrides: Set<String> = ["AXPopover"]
    try assertEqual(
        WindowFilter.isTileable(role: "AXWindow", subrole: "AXDialog", size: CGSize(width: 800, height: 600), excludedSubroles: overrides),
        true
    )
    try assertEqual(
        WindowFilter.isTileable(role: "AXWindow", subrole: "AXPopover", size: CGSize(width: 800, height: 600), excludedSubroles: overrides),
        false
    )
}

func testWindowFilterEmptyOverrideTilesEverythingStandard() throws {
    let result = WindowFilter.isTileable(
        role: "AXWindow",
        subrole: "AXDialog",
        size: CGSize(width: 800, height: 600),
        excludedSubroles: []
    )
    try assertEqual(result, true)
}

func testWindowFilterRejectsZeroSize() throws {
    let zeroWidth = WindowFilter.isTileable(
        role: "AXWindow", subrole: "AXStandardWindow", size: CGSize(width: 0, height: 600),
        excludedSubroles: AXSubrole.excludedDefaults
    )
    let zeroHeight = WindowFilter.isTileable(
        role: "AXWindow", subrole: "AXStandardWindow", size: CGSize(width: 800, height: 0),
        excludedSubroles: AXSubrole.excludedDefaults
    )
    try assertEqual(zeroWidth, false)
    try assertEqual(zeroHeight, false)
}

func testTesseraConfigDefaultExcludedSubroles() throws {
    let config = TesseraConfig()
    try assertEqual(config.excludedSubroles, Array(AXSubrole.excludedDefaults).sorted())
}

// MARK: - Layout presets (masterStack / columns)

private let presetRect = Rect(x: 0, y: 0, width: 1920, height: 1080)
private let presetConfig = TesseraConfig(layoutMode: .masterStack, masterRatio: 0.6)
private func layoutFor(_ ids: [String], mode: LayoutMode = .masterStack) -> [(Window, Rect)] {
    let ws = Workspace(monitorRect: presetRect, config: mode == .masterStack ? presetConfig : TesseraConfig(layoutMode: mode))
    ws.applyPreset(mode, orderedIDs: ids)
    return ws.getLayout()
}
private func rounded(_ r: Rect) -> [Int] {
    [Int(r.x.rounded()), Int(r.y.rounded()), Int(r.width.rounded()), Int(r.height.rounded())]
}

func testLayoutModeCycleOrder() throws {
    let sequence = [LayoutMode.bsp, LayoutMode.columns, LayoutMode.masterStack]
    for mode in sequence {
        try assertEqual(mode.next(), LayoutMode.allCases[(LayoutMode.allCases.firstIndex(of: mode)! + 1) % LayoutMode.allCases.count])
    }
    try assertEqual(LayoutMode(rawValue: "masterStack"), .masterStack)
    try assertEqual(LayoutMode(rawValue: "columns"), .columns)
    try assertNil(LayoutMode(rawValue: "unknown"))
    try assertEqual(TesseraConfig().layoutMode, .bsp)
}

func testMasterStackSingleWindowFillsArea() throws {
    let layout = layoutFor(["A"])
    try assertEqual(layout.count, 1)
    try assertEqual(rounded(layout[0].1), [8, 8, 1904, 1064])
}

func testMasterStackTwoWindowsMasterBetterThanCrisscross() throws {
    let layout = layoutFor(["A", "B"])
    try assertEqual(layout.count, 2)
    let a = layout.first { $0.0.id == "A" }!.1
    let b = layout.first { $0.0.id == "B" }!.1
    try assertEqual(rounded(a), [8, 8, 1139, 1064]) // master = 60% of usable width
    try assertEqual(rounded(b), [1155, 8, 757, 1064]) // stack column on the right
}

func testMasterStackThreeWindowsStackAsRows() throws {
    let layout = layoutFor(["A", "B", "C"])
    try assertEqual(layout.count, 3)
    let a = layout.first { $0.0.id == "A" }!.1
    let b = layout.first { $0.0.id == "B" }!.1
    let c = layout.first { $0.0.id == "C" }!.1
    try assertEqual(rounded(a), [8, 8, 1139, 1064]) // master keeps full height
    try assertEqual(rounded(b), [1155, 8, 757, 528]) // row 1
    try assertEqual(rounded(c), [1155, 544, 757, 528]) // row 2 below row 1
    try assertEqual(Int(b.width), Int(c.width))
    try assertLessThan(b.y, c.y)
}

func testMasterStackSlotPreservedAcrossRetile() throws {
    let first = layoutFor(["A", "B", "C"])
    let second = layoutFor(["A", "B", "C"])
    try assertEqual(second.first { $0.0.id == "A" }!.1, first.first { $0.0.id == "A" }!.1)
    try assertEqual(second.first { $0.0.id == "C" }!.1, first.first { $0.0.id == "C" }!.1)
}

func testMasterStackMasterIsFirstWindow() throws {
    let layout = layoutFor(["B", "A"])
    let b = layout.first { $0.0.id == "B" }!.1
    try assertEqual(rounded(b), [8, 8, 1139, 1064])
}

func testMasterStackRemoveWindowSucceeds() throws {
    let ws = Workspace(monitorRect: presetRect, config: presetConfig)
    ws.applyPreset(.masterStack, orderedIDs: ["A", "B", "C"])
    let removed = ws.removeWindow(id: "B")
    try assertEqual(removed?.id, "B")
    try assertEqual(ws.getLayout().count, 2)
}

func testColumnsGetEqualWidth() throws {
    let layout = layoutFor(["A", "B", "C"], mode: .columns)
    try assertEqual(layout.count, 3)
    let sorted = layout.sorted { $0.1.x < $1.1.x }
    let widths = Set(sorted.map { Int($0.1.width.rounded()) })
    try assertEqual(widths.count, 1)
    let heights = Set(sorted.map { Int($0.1.height.rounded()) })
    try assertEqual(heights.count, 1)
    try assertEqual(Int(sorted[0].1.y.rounded()), 8)
}

func testColumnsSplitAdjustsWithCount() throws {
    let two = layoutFor(["A", "B"], mode: .columns).sorted { $0.1.x < $1.1.x }
    let three = layoutFor(["A", "B", "C"], mode: .columns).sorted { $0.1.x < $1.1.x }
    try assertEqual(Int(two[0].1.width.rounded()), 948)
    try assertLessThan(three[0].1.width, two[0].1.width)
    try assertEqual(two[0].1.x, three[0].1.x)
    try assertLessThan(three[0].1.x, three[1].1.x)
}

func testApplyPresetEmptyClearsTree() throws {
    let ws = Workspace(monitorRect: presetRect, config: presetConfig)
    ws.applyPreset(.masterStack, orderedIDs: ["A"])
    try assert(ws.root != nil, "expected tree after adding A")
    ws.applyPreset(.masterStack, orderedIDs: [])
    try assertNil(ws.root)
}

// MARK: - Per-display layout state (LayoutState)

private func temporaryStateFile() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tessera-layout-\(UUID().uuidString).json")
}

func testLayoutStateDefaultsToNoOverrides() throws {
    let state = LayoutState()
    try assertEqual(state.displayModes.count, 0)
    try assertEqual(state.mode(for: 1001, fallback: .bsp), .bsp)
    try assertEqual(state.mode(for: 1001, fallback: .masterStack), .masterStack)
}

func testLayoutStateOverrideResolutionAndClear() throws {
    var state = LayoutState()
    state.setMode(.masterStack, for: 1001)
    try assertEqual(state.mode(for: 1001, fallback: .bsp), .masterStack)
    try assertEqual(state.mode(for: 1002, fallback: .bsp), .bsp)
    state.setMode(nil, for: 1001)
    try assertEqual(state.mode(for: 1001, fallback: .bsp), .bsp)
    state.setMode(.columns, for: 1003)
    state.setMode(nil, for: 1003)
    try assertEqual(state.displayModes.count, 0)
}

func testLayoutStatePruneDropsUnpluggedDisplays() throws {
    var state = LayoutState(displayModes: ["1001": .masterStack, "1002": .columns, "1003": .bsp])
    state.prune(liveDisplayIDs: [1001, 1003])
    try assertEqual(state.mode(for: 1001, fallback: .bsp), .masterStack)
    try assertEqual(state.mode(for: 1002, fallback: .bsp), .bsp) // pruned → fallback
    try assertEqual(state.displayModes.count, 2)
}

func testLayoutStateStoreRoundTrip() throws {
    let url = temporaryStateFile()
    defer { try? FileManager.default.removeItem(at: url) }
    var state = LayoutState()
    state.setMode(.columns, for: 1001)
    state.setMode(.masterStack, for: 1002)
    try LayoutStateStore.save(state, to: url)
    let loaded = LayoutStateStore.load(from: url)
    try assertEqual(loaded, state)
    try assertEqual(loaded.mode(for: 1001, fallback: .bsp), .columns)
    try assertEqual(loaded.mode(for: 1002, fallback: .bsp), .masterStack)
}

func testLayoutStateStoreMissingAndCorruptFiles() throws {
    let missing = temporaryStateFile()
    defer { try? FileManager.default.removeItem(at: missing) }
    try assertEqual(LayoutStateStore.load(from: missing), LayoutState())

    let corrupt = temporaryStateFile()
    defer { try? FileManager.default.removeItem(at: corrupt) }
    try Data("not json at all {{{".utf8).write(to: corrupt)
    try assertEqual(LayoutStateStore.load(from: corrupt), LayoutState())
}

func testLayoutStateSurvivesDaemonStyleReload() throws {
    // Simulates the daemon boot + reload: save persistable state to disk,
    // "restart" by loading from the same file, and confirm the override
    // (and the fallback for unset displays) come back.
    let url = temporaryStateFile()
    defer { try? FileManager.default.removeItem(at: url) }
    var before = LayoutState()
    before.setMode(.masterStack, for: 1001)
    try LayoutStateStore.save(before, to: url)

    let boot = LayoutStateStore.load(from: url)
    try assertEqual(boot.mode(for: 1001, fallback: .bsp), .masterStack)
    try assertEqual(boot.mode(for: 9999, fallback: .bsp), .bsp)

    let reloaded = LayoutStateStore.load(from: url)
    try assertEqual(reloaded.mode(for: 1001, fallback: .bsp), .masterStack)
    try assertEqual(reloaded, before)
}

func testLayoutStateRoundTripsFullState() throws {
    let url = temporaryStateFile()
    defer { try? FileManager.default.removeItem(at: url) }
    var state = LayoutState()
    state.setMode(.masterStack, for: 1001)
    state.setSplitStates(["A|B": SplitState(ratio: 0.7, orientation: .vertical)], for: 1001)
    state.setFloatRects(["Music|Tracks": FloatRect(x: 20, y: 40, width: 800, height: 600, displayID: 1001)])
    try LayoutStateStore.save(state, to: url)
    let loaded = LayoutStateStore.load(from: url)
    try assertEqual(loaded, state)
    try assertEqual(loaded.splitStates(for: 1001)["A|B"]?.ratio, 0.7)
    try assertEqual(loaded.floatRect(for: "Music|Tracks")?.width, 800)
}

func testLayoutStateOldFileStillDecodes() throws {
    // A state.json written before splitStates/floatRects existed must still
    // load (both new sections default to empty).
    let url = temporaryStateFile()
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(#"{"displayModes":{"1":"columns"}}"#.utf8).write(to: url)
    let loaded = LayoutStateStore.load(from: url)
    try assertEqual(loaded.mode(for: 1, fallback: .bsp), .columns)
    try assertEqual(loaded.splitStates(for: 1).count, 0)
    try assertEqual(loaded.floatRects.count, 0)
}

func testLayoutStateSetSplitStatesEmptyRemovesEntry() throws {
    var state = LayoutState()
    state.setSplitStates(["A|B": SplitState(ratio: 0.7, orientation: .vertical)], for: 1001)
    try assertEqual(state.splitStates.count, 1)
    state.setSplitStates([:], for: 1001)
    try assertEqual(state.splitStates.count, 0)
}

// MARK: - Split state persistence (captureSplitState / applySplitState)

func testCaptureApplyRatiosRoundTripPreservesGeometry() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.applyPreset(.bsp, orderedIDs: ["A", "B"])
    ws.focusWindow(id: "A")
    ws.resizeSplit(delta: 0.2) // A grows → ratio 0.7
    let before = ws.getLayout().first { $0.0.id == "A" }!.1
    try assertEqual(Int(before.width.rounded()), 1330) // 1912*0.7 - 8

    let captured = ws.captureSplitState()
    try assertEqual(captured[SplitStateKey.make(left: "A", right: "B")]?.ratio, 0.7)
    try assertEqual(captured[SplitStateKey.make(left: "A", right: "B")]?.orientation, .vertical)

    // Simulate the daemon re-tile: full tree rebuild + ratio restore.
    let rebuilt = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    rebuilt.applyPreset(.bsp, orderedIDs: ["A", "B"])
    try assertEqual(Int(rebuilt.getLayout().first { $0.0.id == "A" }!.1.width.rounded()), 948) // 50/50
    rebuilt.applySplitState(captured)
    let after = rebuilt.getLayout().first { $0.0.id == "A" }!.1
    try assertEqual(Int(after.width.rounded()), 1330)
    try assertEqual(Int(after.x.rounded()), Int(before.x.rounded()))
}

func testApplySplitStateKeepsSurvivingSplitsAcrossAdds() throws {
    // 1. User tree: A|B at 0.7.
    let before = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    before.applyPreset(.bsp, orderedIDs: ["A", "B"])
    before.focusWindow(id: "A")
    before.resizeSplit(delta: 0.2)
    let persisted = before.captureSplitState()
    try assertEqual(persisted[SplitStateKey.make(left: "A", right: "B")]?.ratio, 0.7)

    // 2. C window arrives → daemon re-tiles [A,B,C] with the persisted state.
    //    The rebuild re-shapes (A is now narrower, so it splits horizontally),
    //    but the surviving A|B grouping keeps its weight via the pair key.
    let retiled = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    retiled.applyPreset(.bsp, orderedIDs: ["A", "B", "C"])
    retiled.applySplitState(persisted)
    let afterAdd = retiled.getLayout().map { "\($0.0.id):\(Int($0.1.x.rounded()))" }
    try assertEqual(afterAdd, ["A:8", "B:677", "C:964"]) // A|B pair holds 0.7 of the left split

    // 3. Daemon persists the retiled state; a restart must reproduce it exactly.
    let retiledState = retiled.captureSplitState()
    try assertEqual(retiledState[SplitStateKey.make(left: "A", right: "B")]?.ratio, 0.7)
    let restart = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    restart.applyPreset(.bsp, orderedIDs: ["A", "B", "C"])
    restart.applySplitState(retiledState)
    let afterRestart = restart.getLayout().map { "\($0.0.id):\(Int($0.1.x.rounded()))" }
    try assertEqual(afterRestart, afterAdd)
}

func testApplySplitStateIgnoresUnknownKeys() throws {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1920, height: 1080))
    ws.applyPreset(.bsp, orderedIDs: ["A", "B"])
    ws.applySplitState([SplitStateKey.make(left: "X", right: "Y"): SplitState(ratio: 0.9, orientation: .vertical),
                        SplitStateKey.make(left: "A", right: "B"): SplitState(ratio: 0.65, orientation: .vertical)])
    // Matching key applies, unmatched keys are ignored.
    let a = ws.getLayout().first { $0.0.id == "A" }!.1
    try assertEqual(Int(a.width.rounded()), 1235) // 1912*0.65 - 8 = 1234.8 → 1235
}

// MARK: - Hotkey model (HotkeyBinding / HotkeyBindings)

func testHotkeyDefaultsCarryDocumentedCombos() throws {
    try assertEqual(HotkeyBindings.defaultDisplay(for: "tile"), "⌘⌥⏎")
    try assertEqual(HotkeyBindings.defaultDisplay(for: "quit"), "⌘⌥⇧Q")
    try assertEqual(HotkeyBindings.defaultDisplay(for: "focusLeft"), "⌘⌥H")
    try assertEqual(HotkeyBindings.defaultDisplay(for: "focusRight"), "⌘⌥L")
    try assertEqual(HotkeyBindings.defaultDisplay(for: "cycleNext"), "⌘⌥↓")
    try assertEqual(HotkeyBindings.defaultDisplay(for: "resizeShrink"), "⌘⌥[")
}

func testHotkeyNormalizedFlagsAliasesAndOrder() throws {
    try assertEqual(HotkeyBindings.normalizedFlags(["alt", "command", "CTRL"]), ["cmd", "opt", "ctrl"])
    try assertEqual(HotkeyBindings.normalizedFlags(["opt", "cmd", "opt", "shift", "unknown"]), ["cmd", "opt", "shift"])
    try assertEqual(HotkeyBindings.normalizedFlags([]), [])
    try assertEqual(HotkeyBindings.normalizedFlags(["capslock", "fn"]), ["fn", "caps"])
}

func testHotkeyMergeKeepsDefaultsWithoutOverrides() throws {
    try assert(HotkeyBindings.merge(defaults: HotkeyBindings.defaults, overrides: nil) == HotkeyBindings.defaults)
    try assert(HotkeyBindings.merge(defaults: HotkeyBindings.defaults, overrides: [:]) == HotkeyBindings.defaults)
}

func testHotkeyMergeIgnoresNoModifierOverride() throws {
    // Regression: an override with no modifiers must be dropped, not bound —
    // the default binding stays intact and no bare-key combo is created.
    let merged = HotkeyBindings.merge(
        defaults: HotkeyBindings.defaults,
        overrides: ["tile": .add(HotkeySpec(keyCode: 8, flags: []))] // 'c', no modifiers
    )
    try assertEqual(merged, HotkeyBindings.defaults)
    try assert(merged.contains { $0.action == "tile" && $0.keyCode == 36 })
    try assert(!merged.contains { $0.keyCode == 8 })
}

func testHotkeyMergeOverrideAddsComboAndKeepsAliases() throws {
    // Overriding focusLeft onto ⌘⌥T (17) adds the new combo while the H (4)
    // and K (40) aliases survive; T was otherwise unclaimed so nothing frees.
    let merged = HotkeyBindings.merge(defaults: HotkeyBindings.defaults,
                                      overrides: ["focusLeft": .add(HotkeySpec(keyCode: 17, flags: ["cmd", "opt"]))])
    try assertEqual(merged.filter { $0.action == "focusLeft" }.count, 3)
    try assert(merged.contains { $0.action == "focusLeft" && $0.keyCode == 17 })
    try assert(merged.contains { $0.action == "focusLeft" && $0.keyCode == 4 })
    try assert(merged.contains { $0.action == "focusLeft" && $0.keyCode == 40 })
    try assert(merged.contains { $0.action == "tile" && $0.keyCode == 36 }) // tile untouched
}

func testHotkeyMergeOverrideFreesOnlyTheClaimedKey() throws {
    // Rebind "remove" onto L (37): focusRight loses its L but keeps J (38).
    let merged = HotkeyBindings.merge(defaults: HotkeyBindings.defaults,
                                      overrides: ["remove": .add(HotkeySpec(keyCode: 37, flags: ["cmd", "opt"]))])
    try assert(merged.contains { $0.action == "remove" && $0.keyCode == 37 })
    try assert(!merged.contains { $0.action == "focusRight" && $0.keyCode == 37 })
    try assert(merged.contains { $0.action == "focusRight" && $0.keyCode == 38 })
}

func testHotkeyDefaultCombosAreUnique() throws {
    let combos = HotkeyBindings.defaults.map(\.display)
    try assertEqual(Set(combos).count, combos.count)
}

func testHotkeyMergeKeepsSameKeyWithOtherModifiers() throws {
    // The example config written on first run overrides focusLeft with ⌘⌥H.
    // That must not strip ⌘⌥⇧H from swapLeft.
    let merged = HotkeyBindings.merge(defaults: HotkeyBindings.defaults,
                                      overrides: ["focusLeft": .add(HotkeySpec(keyCode: 4, flags: ["cmd", "opt"]))])
    try assertEqual(HotkeyBindings.activeCombos(merged, action: "swapLeft"), ["⌘⌥⇧H"])
    try assertEqual(HotkeyBindings.activeCombos(merged, action: "focusLeft"), ["⌘⌥H", "⌘⌥K"])
}

func testHotkeyMergeActiveCombos() throws {
    try assertEqual(HotkeyBindings.activeCombos(HotkeyBindings.defaults, action: "focusLeft"), ["⌘⌥H", "⌘⌥K"])
    try assertEqual(HotkeyBindings.activeCombos(HotkeyBindings.defaults, action: "quit"), ["⌘⌥⇧Q"])
    let merged = HotkeyBindings.merge(defaults: HotkeyBindings.defaults,
                                      overrides: ["focusRight": .add(HotkeySpec(keyCode: 18, flags: ["cmd", "opt"]))])
    try assertEqual(HotkeyBindings.activeCombos(merged, action: "focusRight"), ["⌘⌥1", "⌘⌥L", "⌘⌥J"])
}

func testHotkeyMergePreservesUnknownAction() throws {
    let merged = HotkeyBindings.merge(defaults: HotkeyBindings.defaults,
                                      overrides: ["shutdown": .add(HotkeySpec(keyCode: 44, flags: ["cmd", "opt"]))])
    try assert(merged.contains { $0.action == "shutdown" && $0.keyCode == 44 })
    try assertEqual(merged.count, HotkeyBindings.defaults.count + 1)
}

func testHotkeyKeySymbols() throws {
    try assertEqual(HotkeyBindings.keySymbol(for: 36), "⏎")
    try assertEqual(HotkeyBindings.keySymbol(for: 4), "H")
    try assertEqual(HotkeyBindings.keySymbol(for: 3), "F")
    try assertEqual(HotkeyBindings.keySymbol(for: 125), "↓")
    try assertEqual(HotkeyBindings.keySymbol(for: 49), "Space")
    try assert(HotkeyBindings.keySymbol(for: 255).hasPrefix("Key 0x"))
}

func testHotkeyDisplayUsesCanonicalModifierOrder() throws {
    try assertEqual(HotkeyBinding(action: "tile", keyCode: 36, flags: ["opt", "cmd"]).display, "⌘⌥⏎")
    try assertEqual(HotkeyBinding(action: "quit", keyCode: 12, flags: ["shift", "cmd", "opt"]).display, "⌘⌥⇧Q")
}

func testHotkeyCanonicalActionsCoverDefaults() throws {
    let defaultActions = Set(HotkeyBindings.defaults.map { $0.action })
    let canonical = Set(HotkeyBindings.canonicalActions)
    try assert(defaultActions.isSubset(of: canonical))
    // Only the four directional resizes have no main-mode key; resize mode has them.
    try assertEqual(canonical.subtracting(defaultActions),
                    ["resizeNarrower", "resizeWider", "resizeShorter", "resizeTaller"])
}

func testHotkeyConflictNoneForFreeCombo() throws {
    // ⌘⌥⇧U (keyCode 32) is unused by defaults and not a system shortcut.
    let conflict = HotkeyConflicts.check(action: "tile", keyCode: 32,
                                         flags: ["cmd", "opt", "shift"],
                                         against: HotkeyBindings.defaults)
    try assert(conflict.isEmpty, "expected no conflict, got \(conflict)")
    try assertEqual(conflict.systemShortcut, nil)
}

func testHotkeyConflictExactComboIsRefused() throws {
    // ⌘⌥H is focusLeft's exact combo: claiming it for remove is refused.
    let conflict = HotkeyConflicts.check(action: "remove", keyCode: 4,
                                         flags: ["cmd", "opt"],
                                         against: HotkeyBindings.defaults)
    try assertEqual(conflict.refusedBy?.action, "focusLeft")
    try assertEqual(conflict.refusedBy?.display, "⌘⌥H")
    try assert(!conflict.isEmpty)
    // Self-rebinding the same action is not a conflict.
    let selfBind = HotkeyConflicts.check(action: "focusLeft", keyCode: 4,
                                         flags: ["cmd", "opt"],
                                         against: HotkeyBindings.defaults)
    try assert(selfBind.isEmpty, "rebinding an action to its own combo must not conflict")
    try assertEqual(selfBind.refusedBy, nil)
}

func testHotkeyConflictIgnoresSameKeyDifferentModifiers() throws {
    // ⌘⇧H is free even though ⌘⌥H is focusLeft.
    let conflict = HotkeyConflicts.check(action: "focusUp", keyCode: 4,
                                         flags: ["cmd", "shift"],
                                         against: HotkeyBindings.defaults)
    try assert(conflict.isEmpty, "expected no conflict, got \(conflict)")
}

func testHotkeyConflictFlagsSystemShortcut() throws {
    // ⌘Space is Spotlight; no default binding uses it.
    let space = HotkeyConflicts.check(action: "tile", keyCode: 49, flags: ["command"],
                                      against: HotkeyBindings.defaults)
    try assertEqual(space.systemShortcut, "⌘Space")
    // ⌘⇧4 matches exactly; ⌘⌥⇧4 (extra modifier) does not.
    let shot = HotkeyConflicts.check(action: "tile", keyCode: 21, flags: ["cmd", "shift"],
                                     against: HotkeyBindings.defaults)
    try assertEqual(shot.systemShortcut, "⌘⇧4")
    let notSystem = HotkeyConflicts.check(action: "tile", keyCode: 21, flags: ["cmd", "opt", "shift"],
                                          against: HotkeyBindings.defaults)
    try assertEqual(notSystem.systemShortcut, nil)
}

// MARK: - Key combos, presets and overrides

func testKeyComboParsesAndRoundTrips() throws {
    try assertEqual(HotkeySpec("alt-shift-h"), HotkeySpec(keyCode: 4, flags: ["opt", "shift"]))
    try assertEqual(HotkeySpec("CMD-Option-leftSquareBracket"), HotkeySpec(keyCode: 33, flags: ["cmd", "opt"]))
    try assertEqual(HotkeySpec("cmd-["), HotkeySpec("cmd-leftSquareBracket"))
    try assertEqual(HotkeySpec("esc"), HotkeySpec(keyCode: 53, flags: []))
    for bad in ["", "alt-", "alt", "hyper-h", "alt-alt-h", "alt-nokey", "h-alt"] {
        try assertNil(HotkeySpec(bad))
    }
    for code in UInt16(0)...127 {
        let spec = HotkeySpec(keyCode: code, flags: ["cmd", "opt"])
        try assertEqual(HotkeySpec(spec.configString), spec)
    }
}

func testKeyComboFromKeyPressDropsImpliedFlags() throws {
    try assertEqual(HotkeySpec(pressedKeyCode: 126, flags: ["cmd", "opt", "fn"]), HotkeySpec("cmd-alt-up"))
    try assertEqual(HotkeySpec(pressedKeyCode: 4, flags: ["opt", "caps"]), HotkeySpec("alt-h"))
    try assertEqual(HotkeySpec(pressedKeyCode: 4, flags: ["fn"]).flags, ["fn"])
}

func testHotkeyOverrideDecodesEveryForm() throws {
    let json = #"{"a": {"keyCode": 4, "flags": ["cmd"]}, "b": "alt-h", "c": ["alt-h", "alt-left"], "d": []}"#
    let decoded = try JSONDecoder().decode([String: HotkeyOverride].self, from: Data(json.utf8))
    try assertEqual(decoded["a"], .add(HotkeySpec(keyCode: 4, flags: ["cmd"])))
    try assertEqual(decoded["b"], .exact([HotkeySpec("alt-h")!]))
    try assertEqual(decoded["c"], .exact([HotkeySpec("alt-h")!, HotkeySpec("alt-left")!]))
    try assertEqual(decoded["d"], .exact([]))
    let again = try JSONDecoder().decode([String: HotkeyOverride].self, from: JSONEncoder().encode(decoded))
    try assertEqual(again, decoded)

    let bad = ConfigErrorStatus.decode([String: HotkeyOverride].self, from: Data(#"{"tile": "alt-nope"}"#.utf8), path: "x")
    try assert(bad.error?.message.contains("alt-nope") == true, "the message must name the bad combo: \(bad.error?.message ?? "nil")")
}

func testExactOverrideReplacesAndUnbinds() throws {
    let merged = HotkeyBindings.merge(defaults: HotkeyBindings.defaults, overrides: [
        "focusLeft": .exact([HotkeySpec("alt-h")!]),
        "quit": .exact([]),
    ])
    try assertEqual(HotkeyBindings.activeCombos(merged, action: "focusLeft"), ["⌥H"])
    try assertEqual(HotkeyBindings.activeCombos(merged, action: "quit"), [])
    // A combo without modifiers is a mistake, not a request to unbind.
    let bare = HotkeyBindings.merge(defaults: HotkeyBindings.defaults, overrides: ["quit": .exact([HotkeySpec("q")!])])
    try assertEqual(bare, HotkeyBindings.defaults)
}

func testExactOverridesCanTradeKeys() throws {
    let merged = HotkeyBindings.merge(defaults: HotkeyPreset.aerospace.bindings(in: .main), overrides: [
        "focusLeft": .exact([HotkeySpec("alt-l")!]), "focusRight": .exact([HotkeySpec("alt-h")!]),
    ])
    try assertEqual(HotkeyBindings.activeCombos(merged, action: "focusLeft"), ["⌥L"])
    try assertEqual(HotkeyBindings.activeCombos(merged, action: "focusRight"), ["⌥H"])
}

func testPresetsHaveNoDuplicateCombos() throws {
    for preset in HotkeyPreset.allCases {
        for mode in HotkeyMode.allCases {
            let bindings = preset.bindings(in: mode)
            try assertEqual(Set(bindings.map(\.display)).count, bindings.count)
            try assert(bindings.allSatisfy { HotkeyBindings.isUsable($0.spec, in: mode) })
        }
        for mode in [HotkeyMode.resize, .service] {
            try assert(preset.bindings(in: .main).contains { HotkeyMode.target(of: $0.action) == mode },
                       "\(preset) cannot enter \(mode)")
        }
    }
}

func testAerospacePresetUsesItsDocumentedKeys() throws {
    let bindings = HotkeyBindings.resolve(preset: .aerospace)
    for (action, combo) in [("focusLeft", "⌥H"), ("focusDown", "⌥J"), ("focusUp", "⌥K"), ("focusRight", "⌥L"),
                            ("swapDown", "⌥⇧J"), ("workspace3", "⌥3"), ("moveToWorkspace3", "⌥⇧3"),
                            ("previousWorkspace", "⌥⇥")] {
        try assertEqual(HotkeyBindings.activeCombos(bindings, action: action), [combo])
    }
}

func testModeOverridesStayInTheirMode() throws {
    let bindings = HotkeyBindings.resolve(preset: .tessera, modes: [.resize: ["resizeWider": .exact([HotkeySpec("right")!])]])
    try assertEqual(HotkeyBindings.activeCombos(bindings, action: "resizeWider", mode: .resize), ["→"])
    try assertEqual(bindings.filter { $0.mode != .resize }, HotkeyPreset.tessera.bindings.filter { $0.mode != .resize })
    // H is taken in resize mode, free in service mode.
    let taken = HotkeyConflicts.check(action: "tile", keyCode: 4, flags: [], mode: .resize, against: bindings)
    try assertEqual(taken.refusedBy?.action, "resizeNarrower")
    try assert(HotkeyConflicts.check(action: "tile", keyCode: 4, flags: [], mode: .service, against: bindings).isEmpty)
}

func testRedundantOverridesAreDroppedOnPresetSwitch() throws {
    let kept = HotkeyBindings.removingRedundant([
        "focusLeft": .add(HotkeySpec(keyCode: 4, flags: ["cmd", "opt"])), // from the old example config
        "tile": .add(HotkeySpec(keyCode: 17, flags: ["ctrl"])),
        "quit": .exact([]),
    ], of: .tessera)
    try assertEqual(Set(kept.keys), ["tile", "quit"])
}

func testCatalogCoversEveryAction() throws {
    let main = HotkeyCatalog.sections.filter { $0.mode == .main }.flatMap(\.actions)
    try assertEqual(main.sorted(), HotkeyBindings.canonicalActions.sorted())
    for section in HotkeyCatalog.sections {
        for action in section.actions { try assertNotEqual(HotkeyCatalog.title(of: action), action) }
        let bound = Set(HotkeyPreset.tessera.bindings(in: section.mode).map(\.action))
        if section.mode != .main { try assertEqual(Set(section.actions), bound) }
    }
}

// MARK: - Modes (HotkeyDispatcher)

private func keyPress(_ combo: String, isRepeat: Bool = false) -> CGEvent {
    let spec = HotkeySpec(combo)!
    let event = CGEvent(keyboardEventSource: nil, virtualKey: spec.keyCode, keyDown: true)!
    let masks: [String: CGEventFlags] = ["cmd": .maskCommand, "opt": .maskAlternate, "shift": .maskShift, "ctrl": .maskControl]
    event.flags = CGEventFlags(spec.flags.compactMap { masks[$0] })
    event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
    return event
}

private func makeDispatcher() -> HotkeyDispatcher {
    HotkeyDispatcher(bindings: HotkeyBindings.resolve(preset: .aerospace).map { binding in
        var flags: CGEventFlags = []
        if binding.flags.contains("opt") { flags.insert(.maskAlternate) }
        if binding.flags.contains("shift") { flags.insert(.maskShift) }
        return KeyBinding(keyCode: binding.keyCode, flags: flags, action: binding.action, mode: binding.mode)
    })
}

func testResizeModeUsesBareKeysUntilExit() throws {
    var keys = makeDispatcher()
    try assertEqual(keys.handle(keyPress("h")), .pass)
    try assertEqual(keys.handle(keyPress("alt-r")), .consumed)
    try assertEqual(keys.mode, .resize)
    try assertEqual(keys.handle(keyPress("h")), .action("resizeNarrower"))
    try assertEqual(keys.handle(keyPress("h", isRepeat: true)), .action("resizeNarrower"))
    try assertEqual(keys.handle(keyPress("cmd-h")), .pass)
    try assertEqual(keys.handle(keyPress("alt-h")), .pass) // main keys are off in a mode
    try assertEqual(keys.handle(keyPress("esc")), .consumed)
    try assertEqual(keys.mode, .main)
    try assertEqual(keys.handle(keyPress("esc")), .pass)
}

func testServiceModeEndsAfterOneCommand() throws {
    var keys = makeDispatcher()
    _ = keys.handle(keyPress("alt-shift-semicolon"))
    try assertEqual(keys.mode, .service)
    try assertEqual(keys.handle(keyPress("f")), .action("toggleFloat"))
    try assertEqual(keys.mode, .main)
    // Still holding F must not type into the app in front.
    try assertEqual(keys.handle(keyPress("f", isRepeat: true)), .consumed)
    try assertEqual(keys.handle(keyPress("f")), .pass)
}

func testModeKeyTogglesAndIgnoresRepeats() throws {
    var keys = makeDispatcher()
    _ = keys.handle(keyPress("alt-r"))
    try assertEqual(keys.handle(keyPress("alt-r", isRepeat: true)), .consumed)
    try assertEqual(keys.mode, .resize)
    try assertEqual(keys.handle(keyPress("alt-r")), .consumed)
    try assertEqual(keys.mode, .main)
}

func testHeldToggleRunsOnce() throws {
    var keys = makeDispatcher()
    try assertEqual(keys.handle(keyPress("alt-tab")), .action("previousWorkspace"))
    try assertEqual(keys.handle(keyPress("alt-tab", isRepeat: true)), .consumed)
    try assertEqual(keys.handle(keyPress("alt-h")), .action("focusLeft"))
    try assertEqual(keys.handle(keyPress("alt-h", isRepeat: true)), .action("focusLeft"))
}

func testPausedHotkeysComeBackByThemselves() throws {
    var keys = makeDispatcher()
    let now = Date()
    keys.pausedUntil = now.addingTimeInterval(10)
    try assertEqual(keys.handle(keyPress("alt-h"), now: now), .pass)
    try assertEqual(keys.handle(keyPress("alt-h"), now: now.addingTimeInterval(11)), .action("focusLeft"))
}

func testDaemonStateLabelAndRoundTrip() throws {
    try assertEqual(DaemonState().label, "")
    try assertEqual(DaemonState(workspace: 2).label, "2")
    let state = DaemonState(mode: .resize, workspace: 2)
    try assertEqual(state.label, "2 RESIZE")
    try assertEqual(DaemonState(userInfo: state.userInfo), state)
    try assertEqual(DaemonState(userInfo: nil), DaemonState())
}

// MARK: - Numbered workspaces

private func parkedWindow(_ workspace: WorkspaceID, on display: UInt32 = 1) -> ParkedWindow {
    ParkedWindow(displayID: display, workspace: workspace, frame: Rect(x: 0, y: 0, width: 100, height: 100))
}

func testWorkspaceNumbersFollowSpaces() throws {
    let spaces = [4, 5, 490, 6] // window server IDs, in Mission Control order
    try assertEqual(WorkspaceID(number: 3, spaces: spaces), .space(490))
    try assertEqual(WorkspaceID(number: 5, spaces: spaces), .virtual(5))
    for number in VirtualWorkspaces.numbers {
        try assertEqual(WorkspaceID(number: number, spaces: spaces).number(spaces: spaces), number)
    }
    try assertNil(WorkspaceID.space(99).number(spaces: spaces))
}

func testWorkspaceSwitchRestoresWindowsAndLayout() throws {
    var ws = VirtualWorkspaces()
    try assertEqual(ws.active(on: 1, space: 4), .space(4))

    let memory = WorkspaceMemory(order: ["b", "a"], focused: "a")
    try assertEqual(ws.activate(.virtual(5), from: .space(4), on: 1, leaving: memory), [:])
    ws.park("a", parkedWindow(.space(4)))
    ws.park("b", parkedWindow(.space(4)))
    ws.park("other", parkedWindow(.virtual(6)))
    try assertEqual(ws.active(on: 1, space: 4), .virtual(5))
    try assertEqual(ws.previous(on: 1), .space(4))
    try assertEqual(ws.active(on: 2, space: 7), .space(7)) // displays are independent

    let back = ws.activate(.space(4), from: .virtual(5), on: 1, leaving: WorkspaceMemory())
    try assertEqual(Set(back.keys), ["a", "b"])
    try assertEqual(Set(ws.parked.keys), ["other"])
    try assertEqual(ws.active(on: 1, space: 4), .space(4))
    try assertEqual(ws.memory(of: .space(4), on: 1), memory)
    try assertEqual(ws.previous(on: 1), .virtual(5))
    // Each Space has its own memory.
    try assertEqual(ws.memory(of: .space(5), on: 1), WorkspaceMemory())
}

func testWorkspaceReleasesOrphans() throws {
    var ws = VirtualWorkspaces()
    ws.park("lost display", parkedWindow(.virtual(5), on: 2))
    ws.park("number taken by a new Space", parkedWindow(.virtual(5)))
    ws.park("fine", parkedWindow(.virtual(6)))
    ws.park("Space's own", parkedWindow(.space(4)))
    let released = ws.releaseOrphans(spaceCounts: [1: 5])
    try assertEqual(Set(released.keys), ["lost display", "number taken by a new Space"])
    try assertEqual(Set(ws.parked.keys), ["fine", "Space's own"])
}

func testWorkspaceForgetsClosedWindows() throws {
    var ws = VirtualWorkspaces()
    ws.park("a", parkedWindow(.virtual(2)))
    ws.park("b", parkedWindow(.virtual(2)))
    ws.forget { $0 == "a" }
    try assertEqual(Set(ws.parked.keys), ["b"])
}

func testWorkspaceActionNumbers() throws {
    try assertEqual(VirtualWorkspaces.number(in: "workspace9", prefix: "workspace"), 9)
    try assertEqual(VirtualWorkspaces.number(in: "moveToWorkspace2", prefix: "moveToWorkspace"), 2)
    for bad in ["workspace0", "workspace10", "workspace", "workspacex", "moveToWorkspace2"] {
        try assertNil(VirtualWorkspaces.number(in: bad, prefix: "workspace"))
    }
}

func testParkedFramesSurviveACrash() throws {
    let url = temporaryStateFile()
    defer { try? FileManager.default.removeItem(at: url) }
    var state = LayoutState()
    state.parkedFrames = ["win:42": FloatRect(x: 10, y: 20, width: 400, height: 300, displayID: 1)]
    // The display may be unplugged when the state is saved.
    state.prune(liveDisplayIDs: [2])
    try LayoutStateStore.save(state, to: url)
    try assertEqual(LayoutStateStore.load(from: url), state)
    try assertEqual(state.parkedFrames.count, 1)
}

func testParkingSpotIsRecognized() throws {
    let main = Rect(x: 0, y: 0, width: 1000, height: 800)
    let right = Rect(x: 1000, y: 0, width: 1000, height: 1200)
    for (display, all) in [(main, [main]), (main, [main, right]), (right, [main, right])] {
        let origin = ParkingSpot.origin(width: 400, height: 300, on: display, allDisplays: all)
        try assertEqual(ParkingSpot.isParked(Rect(x: origin.x, y: origin.y, width: 400, height: 300),
                                             allDisplays: all), true)
    }
    try assertEqual(ParkingSpot.isParked(Rect(x: 100, y: 100, width: 400, height: 300), allDisplays: [main]), false)
    // Half off screen is still in use.
    try assertEqual(ParkingSpot.isParked(Rect(x: 800, y: 100, width: 400, height: 300), allDisplays: [main]), false)
}

func testParkingAvoidsNeighbouringDisplays() throws {
    let main = Rect(x: 0, y: 0, width: 1000, height: 800)
    let right = Rect(x: 1000, y: 0, width: 1000, height: 1200)
    let alone = ParkingSpot.origin(width: 400, height: 300, on: main, allDisplays: [main])
    try assertEqual(alone.x, 999)
    try assertEqual(alone.y, 799)
    // With a taller display on the right, the window goes to the left corner.
    let beside = ParkingSpot.origin(width: 400, height: 300, on: main, allDisplays: [main, right])
    try assertEqual(beside.x, -399)
    try assertEqual(ParkingSpot.origin(width: 400, height: 300, on: right, allDisplays: [main, right]).x, 1999)
}

func testParkedWindowReturnsToAVisibleFrame() throws {
    let display = Rect(x: 0, y: 0, width: 1000, height: 800)
    let good = Rect(x: 100, y: 100, width: 400, height: 300)
    try assertEqual(ParkingSpot.returnFrame(good, on: display), good)
    try assertEqual(ParkingSpot.returnFrame(Rect(x: 2000, y: 100, width: 400, height: 300), on: display),
                    Rect(x: 300, y: 250, width: 400, height: 300))
}

func testResizeWindowGrowsFromEitherSide() throws {
    let ws = threeWindowWorkspace()
    try assert(ws.resizeWindow("A", axis: .vertical, by: 100))   // has a split on its right
    try assertEqual(rect(of: "A", in: ws)!.width, 600, accuracy: 0.001)
    try assert(ws.resizeWindow("B", axis: .vertical, by: 100))   // touches the right screen edge
    try assertEqual(rect(of: "B", in: ws)!.width, 500, accuracy: 0.001)
    try assert(ws.resizeWindow("C", axis: .horizontal, by: -100))
    try assertEqual(rect(of: "C", in: ws)!.height, 400, accuracy: 0.001)
    try assert(!ws.resizeWindow("B", axis: .horizontal, by: 100), "nothing above or below B")
}

// MARK: - Rearranging (swap, balance, mouse resize)

/// A(left-top) C(left-bottom) B(right) on 1000x1000 without gaps.
private func threeWindowWorkspace() -> Workspace {
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 1000, height: 1000),
                       config: TesseraConfig(gapSize: 0, outerGap: 0))
    ws.applyPreset(.bsp, orderedIDs: ["A", "C", "B"])
    return ws
}

private func rect(of id: String, in ws: Workspace) -> Rect? {
    ws.getLayout().first { $0.0.id == id }?.1
}

func testNeighborFindsAdjacentWindows() throws {
    let ws = threeWindowWorkspace()
    try assertEqual(ws.neighborID(of: "A", direction: .down), "C")
    try assertEqual(ws.neighborID(of: "C", direction: .right), "B")
    try assertEqual(ws.neighborID(of: "A", direction: .left), nil)
    try assertEqual(ws.neighborID(of: "missing", direction: .left), nil)
}

func testSwapExchangesTilesAndFocusFollows() throws {
    for mode in LayoutMode.allCases {
        let ws = threeWindowWorkspace()
        ws.applyPreset(mode, orderedIDs: ["A", "C", "B"])
        ws.focusWindow(id: "A")
        let (a, b) = (rect(of: "A", in: ws), rect(of: "B", in: ws))
        try assert(ws.swapWindows("A", "B"))
        try assertEqual(rect(of: "A", in: ws), b)
        try assertEqual(rect(of: "B", in: ws), a)
        try assertEqual(ws.focusedWindowID, "A")
        try assert(!ws.swapWindows("A", "A"))
        try assert(!ws.swapWindows("A", "missing"))
    }
}

func testSwapSurvivesRebuild() throws {
    // The daemon rebuilds the tree from order + split states on every tile.
    let ws = threeWindowWorkspace()
    ws.moveEdges(of: "B", left: -200)
    ws.swapWindows("A", "B")
    let rebuilt = threeWindowWorkspace()
    rebuilt.applyPreset(.bsp, orderedIDs: ws.getLayout().map(\.0.id))
    rebuilt.applySplitState(ws.captureSplitState())
    for id in ["A", "B", "C"] { try assertEqual(rect(of: id, in: rebuilt), rect(of: id, in: ws)) }
}

func testBalanceGivesEqualShares() throws {
    // Three windows in a row: a nested vertical split needs 2/3 + 1/2.
    let ws = Workspace(monitorRect: Rect(x: 0, y: 0, width: 900, height: 100),
                       config: TesseraConfig(gapSize: 0, outerGap: 0))
    ws.applyPreset(.bsp, orderedIDs: ["A", "B", "C"])
    try assert(ws.balance())
    for (_, r) in ws.getLayout() { try assertEqual(r.width, 300, accuracy: 0.001) }
    ws.applyPreset(.columns, orderedIDs: ["A", "B"])
    try assert(!ws.balance(), "columns are always equal")
}

func testMoveEdgesResizesBorderingSplit() throws {
    let ws = threeWindowWorkspace()
    // Dragging B's left edge 100pt left widens B and narrows the left column.
    try assert(ws.moveEdges(of: "B", left: -100))
    try assertEqual(rect(of: "B", in: ws)!.width, 600, accuracy: 0.001)
    try assertEqual(rect(of: "A", in: ws)!.width, 400, accuracy: 0.001)
    // Dragging A's bottom edge moves only the inner split.
    try assert(ws.moveEdges(of: "A", bottom: 100))
    try assertEqual(rect(of: "A", in: ws)!.height, 600, accuracy: 0.001)
    try assertEqual(rect(of: "B", in: ws)!.height, 1000, accuracy: 0.001)
    // Screen edges have no split, and ratios stay clamped.
    try assert(!ws.moveEdges(of: "B", right: 50))
    ws.moveEdges(of: "B", left: -5000)
    try assertEqual(rect(of: "A", in: ws)!.width, 200, accuracy: 0.001)
}

func testWindowAtPoint() throws {
    let ws = threeWindowWorkspace()
    try assertEqual(ws.windowID(atX: 10, y: 10), "A")
    try assertEqual(ws.windowID(atX: 10, y: 990), "C")
    try assertEqual(ws.windowID(atX: 990, y: 500), "B")
    try assertEqual(ws.windowID(atX: 2000, y: 500), nil)
}

func testDragGestureClassification() throws {
    let old = Rect(x: 100, y: 100, width: 400, height: 300)
    try assertEqual(DragGesture.classify(from: old, to: old), nil)
    try assertEqual(DragGesture.classify(from: old, to: Rect(x: 102, y: 101, width: 400, height: 300)), nil)
    try assertEqual(DragGesture.classify(from: old, to: Rect(x: 300, y: 100, width: 400, height: 300)), .move)
    try assertEqual(DragGesture.classify(from: old, to: Rect(x: 100, y: 100, width: 450, height: 300)),
                    .resize(left: 0, right: 50, top: 0, bottom: 0))
    try assertEqual(DragGesture.classify(from: old, to: Rect(x: 60, y: 100, width: 440, height: 300)),
                    .resize(left: -40, right: 0, top: 0, bottom: 0))
}

func testLayoutStateWindowOrderRoundTrips() throws {
    var state = LayoutState()
    state.setWindowOrder(["Safari|A", "Notes|B"], for: 1)
    state.setWindowOrder(["Mail|C"], for: 2)
    let decoded = try JSONDecoder().decode(LayoutState.self, from: JSONEncoder().encode(state))
    try assertEqual(decoded, state)
    state.prune(liveDisplayIDs: [1])
    try assertEqual(state.windowOrder(for: 1), ["Safari|A", "Notes|B"])
    try assertEqual(state.windowOrder(for: 2), [])
    let legacy = try JSONDecoder().decode(LayoutState.self, from: Data(#"{"displayModes":{}}"#.utf8))
    try assertEqual(legacy.windowOrders, [:])
}

// MARK: - Update model (ReleaseVersion / UpdateAppcast)

func testVersionCompareAcceptsAlphanumericComponents() throws {
    try assert(ReleaseVersion.isNewer("v0.5.0", than: "0.4.0"))
    try assert(ReleaseVersion.isNewer("0.5", than: "v0.4.9"))
    try assert(ReleaseVersion.isNewer("1.0.0", than: "0.99.99"))
    try assert(!ReleaseVersion.isNewer("0.4.0", than: "v0.4.0"))
    try assert(!ReleaseVersion.isNewer("v0.4.0", than: "0.4.0"))
    try assert(!ReleaseVersion.isNewer("0.3.9", than: "0.4.0"))
    try assert(!ReleaseVersion.isNewer("0.4.0-beta1", than: "0.4.0")) // prerelease < release
}

func testVersionCompareShorterForms() throws {
    try assert(ReleaseVersion.isNewer("0.5", than: "0.4"))
    try assertEqual(ReleaseVersion.compare("0.5", "0.5.0"), 0)
    try assertEqual(ReleaseVersion.compare("v1", "0.1.0"), 1)
    try assertEqual(ReleaseVersion.compare("0.4.0", "0.4"), 0)
}

func testAppcastParseReturnsNewer() throws {
    let appcast = """
    {"version":"0.5.0","tag":"v0.5.0","url":"https://example.com/x.zip","sha256":"abc","size":1234567}
    """.data(using: .utf8)!
    let info = try UpdateAppcast.parse(appcast, currentVersion: "0.4.0")
    try assert(info != nil, "expected an update to be reported")
    try assertEqual(info?.version, "0.5.0")
    try assertEqual(info?.size, 1234567)
}

func testAppcastParseNilWhenOlderOrEqual() throws {
    let appcast = """
    {"version":"0.4.0","tag":"v0.4.0","url":"https://example.com/x.zip","sha256":"abc","size":1}
    """.data(using: .utf8)!
    try assertNil(try UpdateAppcast.parse(appcast, currentVersion: "0.4.0"))
    try assertNil(try UpdateAppcast.parse(appcast, currentVersion: "0.5.0"))
}

func testAppcastParseThrowsOnMalformedData() throws {
    let bad = "{not json".data(using: .utf8)!
    do {
        _ = try UpdateAppcast.parse(bad, currentVersion: "0.4.0")
        throw TestError.assertionFailed("expected decode failure")
    } catch is DecodingError {
        // expected
    }
}

func expectUpdateError(_ expected: UpdateVerificationError, _ body: () throws -> Void) throws {
    do { try body() } catch let error as UpdateVerificationError {
        try assertEqual(error, expected)
        return
    }
    throw TestError.assertionFailed("expected \(expected)")
}

func testUpdateSignature() throws {
    let key = Curve25519.Signing.PrivateKey()
    let pub = key.publicKey.rawRepresentation.base64EncodedString()
    let data = Data("{\"version\":\"0.5.0\"}".utf8)
    let sig = Data((try key.signature(for: data).base64EncodedString() + "\n").utf8)
    try UpdateVerifier.verifySignature(of: data, signature: sig, publicKeyBase64: pub)
    try expectUpdateError(.invalidSignature) { // tampered content
        try UpdateVerifier.verifySignature(of: data + Data(" ".utf8), signature: sig, publicKeyBase64: pub)
    }
    try expectUpdateError(.invalidSignature) { // signed by a different key
        try UpdateVerifier.verifySignature(of: data, signature: sig)
    }
    try expectUpdateError(.invalidSignature) { // garbage
        try UpdateVerifier.verifySignature(of: data, signature: Data("nope".utf8), publicKeyBase64: pub)
    }
}

func testEmbeddedUpdateKeyIsValid() throws {
    let raw = Data(base64Encoded: UpdateVerifier.publicKeyBase64)
    try assert(raw != nil, "embedded key is not base64")
    _ = try Curve25519.Signing.PublicKey(rawRepresentation: raw!)
}

func testUpdatePackageChecks() throws {
    let data = Data("abc".utf8)
    let sha = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    func info(_ sha: String, _ size: Int) -> UpdateReleaseInfo {
        UpdateReleaseInfo(version: "1.0.0", tag: "v1.0.0", url: "https://example.com", sha256: sha, size: size)
    }
    try UpdateVerifier.verifyPackage(data, matches: info(sha, 3))
    try expectUpdateError(.sizeMismatch) { try UpdateVerifier.verifyPackage(data, matches: info(sha, 4)) }
    try expectUpdateError(.checksumMismatch) {
        try UpdateVerifier.verifyPackage(Data("abd".utf8), matches: info(sha, 3))
    }
}

// MARK: - Runner


// MARK: - Animation curves

/// Every curve must start at 0, land exactly on 1, and never pass the target —
/// an overshoot would push a window into its neighbour's tile for a few frames.
func testEveryCurveStartsAtZeroAndLandsOnOne() throws {
    for curve in AnimationCurve.allCases {
        try assert(abs(curve.value(at: 0)) < 1e-9, "\(curve.rawValue) starts at \(curve.value(at: 0))")
        try assert(abs(curve.value(at: 1) - 1) < 1e-9, "\(curve.rawValue) lands at \(curve.value(at: 1))")
    }
}

func testEveryCurveIsMonotonic() throws {
    let samples = 200
    for curve in AnimationCurve.allCases {
        var previous = curve.value(at: 0)
        for i in 1...samples {
            let value = curve.value(at: Double(i) / Double(samples))
            try assert(value >= previous - 1e-12,
                       "\(curve.rawValue) went backwards: \(previous) -> \(value) at step \(i)")
            previous = value
        }
    }
}

func testCurveClampsOutOfRangeProgress() throws {
    for curve in AnimationCurve.allCases {
        try assertEqual(curve.value(at: -5), 0)
        try assertEqual(curve.value(at: 7), 1)
    }
}

func testCurveShapesMatchTheirNames() throws {
    try assertEqual(AnimationCurve.linear.value(at: 0.25), 0.25, accuracy: 1e-12)
    try assertEqual(AnimationCurve.easeOutQuad.value(at: 0.5), 0.75, accuracy: 1e-12)
    try assertEqual(AnimationCurve.easeOut.value(at: 0.5), 0.875, accuracy: 1e-12)
    // easeInEaseOut is symmetric about the midpoint.
    try assertEqual(AnimationCurve.easeInEaseOut.value(at: 0.5), 0.5, accuracy: 1e-12)
    try assertEqual(AnimationCurve.easeInEaseOut.value(at: 0.25),
                    1 - AnimationCurve.easeInEaseOut.value(at: 0.75), accuracy: 1e-12)
}

func testEaseOutIsSnappierThanEaseOutQuadEarlyOn() throws {
    // More progress early = the window covers ground sooner and settles longer.
    try assert(AnimationCurve.easeOut.value(at: 0.2) > AnimationCurve.easeOutQuad.value(at: 0.2))
    try assert(AnimationCurve.easeOut.value(at: 0.2) < 1.0)
}

func testSpringIsSlowerToSettleThanEaseOut() throws {
    // Carries momentum, so it lags easeOut at the same duration.
    try assert(AnimationCurve.spring.value(at: 0.3) < AnimationCurve.easeOut.value(at: 0.3))
}

func testCurveParsesConfigValuesLeniently() throws {
    try assertEqual(AnimationCurve(configValue: "easeOut"), .easeOut)
    try assertEqual(AnimationCurve(configValue: "  EaseOutQuad  "), .easeOutQuad)
    try assertEqual(AnimationCurve(configValue: "easeout"), .easeOut)
    try assertEqual(AnimationCurve(configValue: "SPRING"), .spring)
    // Unknown, misspelled or empty must not disable motion.
    try assertEqual(AnimationCurve(configValue: "wobble"), .default)
    try assertEqual(AnimationCurve(configValue: ""), .default)
}

func testDefaultCurvePreservesHistoricalFeel() throws {
    // Changing the default would silently alter motion for every existing install.
    try assertEqual(AnimationCurve.default, .easeOutQuad)
    try assertEqual(TesseraConfig().animationCurve, .easeOutQuad)
    try assertEqual(TesseraConfig().animationStagger, 0.0)
}

// MARK: - Window motion

private let motionStart = Rect(x: 0, y: 0, width: 400, height: 800)
private let motionEnd = Rect(x: 600, y: 100, width: 800, height: 300)

func testMotionInterpolatesTheWholeFrame() throws {
    let motion = WindowMotion(from: motionStart, to: motionEnd, start: 10, duration: 0.2, curve: .linear)
    try assertEqual(motion.frame(at: 9), motionStart) // staggered: not started yet
    try assertEqual(motion.frame(at: 10), motionStart)
    let middle = motion.frame(at: 10.1)
    try assertEqual(middle.x, 300, accuracy: 1e-6)
    try assertEqual(middle.y, 50, accuracy: 1e-6)
    try assertEqual(middle.width, 600, accuracy: 1e-6)
    try assertEqual(middle.height, 550, accuracy: 1e-6)
    try assertEqual(motion.frame(at: 10.3), motionEnd)
    try assert(!motion.isFinished(at: 10.19) && motion.isFinished(at: 10.21))
}

func testMotionWithoutDurationIsAlreadyThere() throws {
    let motion = WindowMotion(from: motionStart, to: motionEnd, start: 0, duration: -1, curve: .spring)
    try assertEqual(motion.frame(at: 0), motionEnd)
}

/// A held resize key redirects the glide many times a second. Neither the
/// position nor the speed may jump when that happens.
func testRedirectedMotionKeepsPlaceAndSpeed() throws {
    let motion = WindowMotion(from: motionStart, to: motionEnd, start: 0, duration: 0.2, curve: .easeOut)
    let further = Rect(x: 900, y: 100, width: 800, height: 300)
    let redirected = motion.redirected(to: further, at: 0.1, duration: 0.2)
    try assertEqual(redirected.frame(at: 0.1), motion.frame(at: 0.1))
    let before = (motion.frame(at: 0.1).x - motion.frame(at: 0.099).x) / 0.001
    let after = (redirected.frame(at: 0.101).x - redirected.frame(at: 0.1).x) / 0.001
    try assert(abs(before - after) < before * 0.05, "speed jumped from \(before) to \(after)")
    try assertEqual(redirected.frame(at: 0.3), further)
}

func testRedirectedMotionNeverOvershoots() throws {
    let motion = WindowMotion(from: motionStart, to: motionEnd, start: 0, duration: 0.2, curve: .easeOut)
    // Just ahead, right here, and back where it came from.
    for x in [450.0, 375, 0] {
        let from = motion.frame(at: 0.05).x
        let redirected = motion.redirected(to: Rect(x: x, y: 0, width: 400, height: 800), at: 0.05, duration: 0.2)
        var previous = from
        for step in 1...100 {
            let now = redirected.frame(at: 0.05 + 0.2 * Double(step) / 100).x
            try assert(x >= from ? now >= previous - 1e-6 && now <= x + 1e-6 : now <= previous + 1e-6 && now >= x - 1e-6,
                       "target \(x): went from \(previous) to \(now)")
            previous = now
        }
    }
}

func testRoundedEdgesKeepAStillEdgeStill() throws {
    // The right edge stays at 1000 while the left one moves.
    for step in 0...20 {
        let left = 500 + Double(step) * 0.3
        let rect = Rect(x: left, y: 0, width: 1000 - left, height: 10).roundedEdges
        try assertEqual(rect.x + rect.width, 1000)
    }
}

func testAutoFloatFits() throws {
    let screen = Rect(x: 0, y: 0, width: 1000, height: 800)
    let tile = Rect(x: 500, y: 0, width: 500, height: 800)
    func fits(_ width: Double, _ height: Double) -> Bool {
        AutoFloat.fits(width: width, height: height, tile: tile, screen: screen, threshold: 5)
    }
    try assert(fits(500, 800))
    try assert(fits(505, 800))
    try assert(!fits(506, 800)) // reaches past the screen
    try assert(fits(250, 800))
    try assert(!fits(249, 800)) // lost in its tile
    try assert(!fits(500, 399))
}

// MARK: - Config error status

private struct ConfigErrorProbe: Codable {
    var gapSize: Double?
}

func testMalformedConfigJSONReportsReason() throws {
    let malformed = Data("{\"gapSize\": 8,".utf8)
    let result = ConfigErrorStatus.decode(ConfigErrorProbe.self, from: malformed, path: "/tmp/config.json")
    try assertNil(result.value)
    guard let record = result.error else { throw TestError.assertionFailed("no error recorded for malformed JSON") }
    try assertEqual(record.path, "/tmp/config.json")
    try assert(!record.message.isEmpty, "error message is empty")
}

func testTypeMismatchReportsOffendingKey() throws {
    let wrongType = Data("{\"gapSize\": \"wide\"}".utf8)
    let result = ConfigErrorStatus.decode(ConfigErrorProbe.self, from: wrongType, path: "/tmp/config.json")
    try assertNil(result.value)
    guard let message = result.error?.message else { throw TestError.assertionFailed("no error recorded") }
    try assert(message.contains("gapSize"), "message \"\(message)\" does not name the key")
}

func testValidConfigJSONReportsNoError() throws {
    let valid = Data("{\"gapSize\": 8}".utf8)
    let result = ConfigErrorStatus.decode(ConfigErrorProbe.self, from: valid, path: "/tmp/config.json")
    try assertNil(result.error)
    try assertEqual(result.value?.gapSize, 8)
}

func testConfigErrorRecordRoundTripsThroughFile() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("tessera-config-error-test-\(UUID().uuidString)/config-error.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let record = ConfigErrorRecord(path: "/x/config.json", message: "gapSize: bad")
    ConfigErrorStatus.save(record, to: url)
    try assertEqual(ConfigErrorStatus.read(from: url), record)
    ConfigErrorStatus.save(nil, to: url)
    try assertNil(ConfigErrorStatus.read(from: url))
}

func testOnboardingRowsAreFixedAndLinkToSettingsPanes() throws {
    let rows = PermissionOnboarding.rows(accessibility: .granted, inputMonitoring: .granted)
    try assertEqual(rows.map(\.grant), [.accessibility, .inputMonitoring])
    try assertEqual(rows[0].settingsURL,
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    try assertEqual(rows[1].settingsURL,
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    try assertEqual(rows[1].title, "Input Monitoring")
}

func testOnboardingStatusTextForEveryGrantState() throws {
    try assertEqual(PermissionOnboarding.statusText(for: .accessibility, status: .granted), "Granted")
    try assertEqual(PermissionOnboarding.statusText(for: .inputMonitoring, status: .granted), "Granted")
    try assert(PermissionOnboarding.statusText(for: .accessibility, status: .notGranted).hasPrefix("Not granted"),
               "accessibility not-granted text")
    try assert(PermissionOnboarding.statusText(for: .inputMonitoring, status: .notGranted).hasPrefix("Not granted"),
               "input monitoring not-granted text")
    let unknown = PermissionOnboarding.statusText(for: .inputMonitoring, status: .unknown)
    try assert(unknown.hasPrefix("Unknown"), "unknown status must say so")
    try assert(!unknown.contains("Granted"), "unknown must not read as granted")
}

func testOnboardingRowCarriesProbedStatus() throws {
    let rows = PermissionOnboarding.rows(accessibility: .notGranted, inputMonitoring: .unknown)
    try assertEqual(rows[0].status, .notGranted)
    try assertEqual(rows[1].status, .unknown)
    try assertEqual(rows[1].statusText, PermissionOnboarding.statusText(for: .inputMonitoring, status: .unknown))
}

func testOnboardingSummaryCombinations() throws {
    try assertEqual(PermissionOnboarding.summary(accessibility: .granted, inputMonitoring: .granted),
                    "All permissions granted.")
    try assert(PermissionOnboarding.summary(accessibility: .notGranted, inputMonitoring: .granted)
        .hasPrefix("Permissions still needed"), "missing accessibility should ask for more")
    try assert(PermissionOnboarding.summary(accessibility: .granted, inputMonitoring: .notGranted)
        .hasPrefix("Permissions still needed"), "missing input monitoring should ask for more")
    try assert(PermissionOnboarding.summary(accessibility: .granted, inputMonitoring: .unknown)
        .contains("cannot be verified"), "unknown alone should not claim success or failure")
}

func testFirstLaunchFlagGatesAutomaticOnboarding() throws {
    try assert(PermissionOnboarding.shouldShowOnFirstLaunch(hasShownBefore: false), "first launch shows window")
    try assert(!PermissionOnboarding.shouldShowOnFirstLaunch(hasShownBefore: true), "later launches stay quiet")
    try assert(PermissionOnboarding.terminalCaveat.contains("terminal"), "caveat names the terminal lineage")
}

func testAutoFloatStaysTiledAtOrBelowThreshold() throws {
    try assertEqual(AutoFloat.shouldAutoFloat(overflow: 0, threshold: 50), false)
    try assertEqual(AutoFloat.shouldAutoFloat(overflow: 5, threshold: 50), false)
    // Exactly at the threshold is tolerated; only strictly more floats.
    try assertEqual(AutoFloat.shouldAutoFloat(overflow: 50, threshold: 50), false)
}

func testAutoFloatFloatsAboveThreshold() throws {
    try assertEqual(AutoFloat.shouldAutoFloat(overflow: 50.5, threshold: 50), true)
    try assertEqual(AutoFloat.shouldAutoFloat(overflow: 200, threshold: 50), true)
    // A zero threshold floats on any overflow at all.
    try assertEqual(AutoFloat.shouldAutoFloat(overflow: 1, threshold: 0), true)
}

func testAutoFloatThresholdConfigParsing() throws {
    try assertEqual(AutoFloat.overflowThreshold(from: nil), 5)
    try assertEqual(AutoFloat.overflowThreshold(from: 120), 120)
    try assertEqual(AutoFloat.overflowThreshold(from: 0), 0)
    try assertEqual(AutoFloat.overflowThreshold(from: 500), 500)
    // Out-of-range, non-finite values fall back to the default of 5.
    try assertEqual(AutoFloat.overflowThreshold(from: -1), 5)
    try assertEqual(AutoFloat.overflowThreshold(from: 501), 5)
    try assertEqual(AutoFloat.overflowThreshold(from: .nan), 5)
    try assertEqual(AutoFloat.overflowThreshold(from: .infinity), 5)
    try assertEqual(TesseraConfig().autoFloatOverflowThreshold, 5)
}

let tests: [(String, () throws -> Void)] = [
    ("Key combo parses and round trips", testKeyComboParsesAndRoundTrips),
    ("Key combo from key press drops implied flags", testKeyComboFromKeyPressDropsImpliedFlags),
    ("Hotkey override decodes every form", testHotkeyOverrideDecodesEveryForm),
    ("Exact override replaces and unbinds", testExactOverrideReplacesAndUnbinds),
    ("Exact overrides can trade keys", testExactOverridesCanTradeKeys),
    ("Presets have no duplicate combos", testPresetsHaveNoDuplicateCombos),
    ("Aerospace preset uses its documented keys", testAerospacePresetUsesItsDocumentedKeys),
    ("Mode overrides stay in their mode", testModeOverridesStayInTheirMode),
    ("Redundant overrides are dropped on preset switch", testRedundantOverridesAreDroppedOnPresetSwitch),
    ("Catalog covers every action", testCatalogCoversEveryAction),
    ("Resize mode uses bare keys until exit", testResizeModeUsesBareKeysUntilExit),
    ("Service mode ends after one command", testServiceModeEndsAfterOneCommand),
    ("Mode key toggles and ignores repeats", testModeKeyTogglesAndIgnoresRepeats),
    ("Held toggle runs once", testHeldToggleRunsOnce),
    ("Paused hotkeys come back by themselves", testPausedHotkeysComeBackByThemselves),
    ("Daemon state label and round trip", testDaemonStateLabelAndRoundTrip),
    ("Workspace switch restores windows and layout", testWorkspaceSwitchRestoresWindowsAndLayout),
    ("Workspace releases orphans", testWorkspaceReleasesOrphans),
    ("Workspace numbers follow Spaces", testWorkspaceNumbersFollowSpaces),
    ("Workspace forgets closed windows", testWorkspaceForgetsClosedWindows),
    ("Workspace action numbers", testWorkspaceActionNumbers),
    ("Parked frames survive a crash", testParkedFramesSurviveACrash),
    ("Parking spot is recognized", testParkingSpotIsRecognized),
    ("Parking avoids neighbouring displays", testParkingAvoidsNeighbouringDisplays),
    ("Parked window returns to a visible frame", testParkedWindowReturnsToAVisibleFrame),
    ("Resize window grows from either side", testResizeWindowGrowsFromEitherSide),
    ("Auto-float stays tiled at or below the threshold", testAutoFloatStaysTiledAtOrBelowThreshold),
    ("Auto-float floats windows above the threshold", testAutoFloatFloatsAboveThreshold),
    ("Auto-float threshold parses and falls back to 5 when out of range", testAutoFloatThresholdConfigParsing),
    ("Every animation curve starts at 0 and lands on 1", testEveryCurveStartsAtZeroAndLandsOnOne),
    ("Every animation curve is monotonic (never overshoots)", testEveryCurveIsMonotonic),
    ("Animation curves clamp out-of-range progress", testCurveClampsOutOfRangeProgress),
    ("Animation curve shapes match their names", testCurveShapesMatchTheirNames),
    ("Ease Out is snappier than Ease Out Quad early on", testEaseOutIsSnappierThanEaseOutQuadEarlyOn),
    ("Spring settles slower than Ease Out", testSpringIsSlowerToSettleThanEaseOut),
    ("Animation curve parses config values leniently", testCurveParsesConfigValuesLeniently),
    ("Default curve preserves historical feel", testDefaultCurvePreservesHistoricalFeel),
    ("Motion interpolates the whole frame", testMotionInterpolatesTheWholeFrame),
    ("Motion without duration is already there", testMotionWithoutDurationIsAlreadyThere),
    ("Redirected motion keeps place and speed", testRedirectedMotionKeepsPlaceAndSpeed),
    ("Redirected motion never overshoots", testRedirectedMotionNeverOvershoots),
    ("Rounded edges keep a still edge still", testRoundedEdgesKeepAStillEdgeStill),
    ("Auto-float fit check", testAutoFloatFits),
    ("Add first window fills usable area", testAddFirstWindowFillsUsableArea),
    ("Second window splits vertically by default", testSecondWindowSplitsVerticallyByDefault),
    ("Third window splits horizontal on focused", testThirdWindowSplitsHorizontalOnFocused),
    ("Focus stays on existing window", testFocusStaysOnExistingWindow),
    ("Remove gives survivor the whole area", testRemoveWindowGivesSurvivorTheWholeArea),
    ("Remove reflows collapsed subtree", testRemoveWindowReflowsCollapsedSubtree),
    ("Rekey drops states naming unknown windows", testRekeyDropsStatesNamingUnknownWindows),
    ("Rekey with mismatched counts yields nothing", testRekeyWithMismatchedCountsYieldsNothing),
    ("Split state key round-trips", testSplitStateKeyRoundTrips),
    ("Split state key survives pipes in names", testSplitStateKeySurvivesPipesInNames),
    ("Split state key rejects foreign keys", testSplitStateKeyRejectsForeignKeys),
    ("Captured split state survives a fresh pass", testCapturedSplitStateSurvivesAFreshDiscoveryPass),
    ("Split identity ignores title", testSplitIdentityIgnoresTitle),
    ("Split identity keeps same-titled windows apart", testSplitIdentityKeepsSameTitledWindowsApart),
    ("Ambiguous fallback identities are dropped", testAmbiguousFallbackIdentitiesAreDropped),
    ("Unambiguous map keeps unique identities", testUnambiguousMapKeepsUniqueIdentities),
    ("Split state survives title change across passes", testSplitStateSurvivesTitleChangeAcrossPasses),
    ("Resize ratio survives apply via stable keys", testResizeRatioSurvivesApplyThroughStableKeys),
    ("New window can get focus", testNewWindowCanGetFocus),
    ("Remove window collapses tree", testRemoveWindowCollapsesTree),
    ("Remove focused window collapses and refocuses", testRemoveFocusedWindowCollapsesAndRefocuses),
    ("Focus window by ID", testFocusWindowByID),
    ("Focus nonexistent window returns false", testFocusNonexistentWindowReturnsFalse),
    ("Removing last window empties workspace", testRemovingLastWindowEmptiesWorkspace),
    ("Remove from empty workspace returns nil", testRemoveFromEmptyWorkspaceReturnsNil),
    ("Remove middle window from three", testRemoveMiddleWindowFromThree),
    ("Deeply nested tree seven windows", testDeeplyNestedTreeSevenWindows),
    ("Add/remove cycle preserves correctness", testAddRemoveCyclePreservesCorrectness),
    ("Large monitor rect", testLargeMonitorRect),
    ("Total area invariant no gaps", testTotalAreaInvariantNoGaps),
    // Focus navigation
    ("FocusedWindowID on empty workspace is nil", testFocusedWindowIDOnEmptyWorkspace),
    ("FocusedWindowID after add", testFocusedWindowIDAfterAdd),
    ("FocusedWindowID after focusRight", testFocusedWindowIDAfterFocusRight),
    ("FocusedWindowID after focusLeft round-trip", testFocusedWindowIDAfterFocusLeft),
    ("FocusLeft at edge returns false", testFocusLeftAtEdgeReturnsFalse),
    ("FocusRight at edge returns false", testFocusRightAtEdgeReturnsFalse),
    ("FocusRight moves to rightmost window", testFocusRightMovesToRightmostWindow),
    ("FocusLeft moves to leftmost window", testFocusLeftMovesToLeftmostWindow),
    ("FocusRight after remove returns false when stacked", testFocusRightAfterRemoveReturnsFalseWhenStacked),
    ("FocusLeft on empty workspace returns false", testFocusLeftOnEmptyWorkspaceReturnsFalse),
    ("FocusRight on empty workspace returns false", testFocusRightOnEmptyWorkspaceReturnsFalse),
    // KeyBinding
    ("KeyBinding tile matches correctly", testKeyBindingTileMatchesCorrectly),
    ("KeyBinding wrong keyCode does not match", testKeyBindingWrongKeyCodeDoesNotMatch),
    ("KeyBinding missing flags does not match", testKeyBindingMissingFlagsDoesNotMatch),
    ("KeyBinding extra flags still matches", testKeyBindingExtraFlagsStillMatches),
    ("KeyBinding empty flags never match", testKeyBindingEmptyFlagsNeverMatch),
    // Fullscreen binding
    ("KeyBinding fullscreen matches", testKeyBindingFullscreenMatches),
    ("KeyBinding fullscreen wrong keyCode", testKeyBindingFullscreenWrongKeyCode),
    ("KeyBinding fullscreen missing flags", testKeyBindingFullscreenMissingFlags),
    // ScreenManager
    ("ScreenManager rect conversion main display", testScreenManagerRectConversionMainDisplay),
    ("ScreenManager rect conversion display above", testScreenManagerRectConversionDisplayAbove),
    ("ScreenManager rect conversion display above misaligned heights", testScreenManagerRectConversionDisplayAboveMisalignedHeights),
    ("ScreenManager rect conversion display right", testScreenManagerRectConversionDisplayRight),
    ("Display containing point", testDisplayContainingPoint),
    ("Display containing window center", testDisplayContainingWindowCenter),
    ("Display containing off-screen returns nil", testDisplayContainingOffScreenReturnsNil),
    ("Desktop wallpaper detection across displays", testDesktopWallpaperDetection),
    ("Desktop wallpaper spanning multiple displays", testDesktopWallpaperSpansMultipleDisplays),
    // Split direction toggle
    ("Toggle split vertical to horizontal", testToggleSplitVerticalToHorizontal),
    ("Toggle split round trip", testToggleSplitRoundTrip),
    ("Toggle split single window returns false", testToggleSplitSingleWindowReturnsFalse),
    ("Toggle split nested only affects focused split", testToggleSplitNestedOnlyAffectsFocusedSplit),
    ("Toggle split preserves gap inset", testToggleSplitPreservesGapInset),
    // Resize split
    ("Resize split single window returns false", testResizeSplitSingleWindowReturnsFalse),
    ("Resize split grows focused right child", testResizeSplitGrowsFocusedRightChild),
    ("Resize split shrinks focused right child", testResizeSplitShrinksFocusedRightChild),
    ("Resize split round trip restores equal split", testResizeSplitRoundTripRestoresEqualSplit),
    ("Resize split clamps to min/max", testResizeSplitClampsToMinMax),
    ("Resize split ratio survives toggle direction", testResizeSplitRatioSurvivesToggleDirection),
    // WindowOrdering (slot preservation)
    ("WindowOrdering preserves previous order", testWindowOrderingPreservesPreviousOrder),
    ("WindowOrdering sorts all when no previous order", testWindowOrderingSortsEverythingWhenNoPreviousOrder),
    ("WindowOrdering drops removed windows from previous order", testWindowOrderingDropsRemovedWindowsFromPreviousOrder),
    ("WindowOrdering matches each item once", testWindowOrderingMatchesEachItemOnce),
    // Slot preservation
    ("Rebuild with same set keeps identical slots", testRebuildWithSameSetKeepsIdenticalSlots),
    ("New window takes tail slot", testNewWindowTakesTailSlot),
    ("Sticky window keeps leftmost slot despite discovery order", testStickyWindowKeepsLeftmostSlotDespiteDiscoveryOrder),
    ("Reassign layout order keeps focus", testReassignLayoutOrderKeepsFocus),
    ("AppTilingRule decodes sticky", testAppTilingRuleDecodesSticky),
    ("AppTilingRule decodes from config dict", testAppTilingRuleDecodesFromConfigDict),
    // WindowFilter (role/subrole classification)
    ("WindowFilter standard window passes", testWindowFilterStandardWindowPasses),
    ("WindowFilter rejects non-window role", testWindowFilterRejectsNonWindowRole),
    ("WindowFilter rejects nil role", testWindowFilterRejectsNilRole),
    ("WindowFilter nil subrole accepted", testWindowFilterNilSubroleAccepted),
    ("WindowFilter rejects each default excluded subrole", testWindowFilterRejectsEachDefaultExcludedSubrole),
    ("WindowFilter: listed window is on screen", testWindowFilterOnScreenWhenListed),
    ("WindowFilter: unlisted window is off screen", testWindowFilterOffScreenWhenNotListed),
    ("WindowFilter: unknown on-screen state counts as on screen", testWindowFilterOnScreenWhenUnknown),
    ("WindowFilter excludes native fullscreen windows", testWindowFilterExcludesNativeFullscreen),
    ("WindowFilter excludes off-screen windows", testWindowFilterExcludesOffScreenWindow),
    ("WindowFilter keeps visible windows", testWindowFilterKeepsVisibleWindow),
    ("MacWindow defaults to visible, not fullscreen", testMacWindowDefaultsToVisibleNonFullscreen),
    ("WindowFilter config override replaces defaults", testWindowFilterConfigOverrideReplacesDefaults),
    ("WindowFilter empty override tiles everything standard", testWindowFilterEmptyOverrideTilesEverythingStandard),
    ("WindowFilter rejects zero size", testWindowFilterRejectsZeroSize),
    ("TesseraConfig default excludedSubroles", testTesseraConfigDefaultExcludedSubroles),
    // Layout presets
    ("LayoutMode cycle order + raw values", testLayoutModeCycleOrder),
    ("masterStack single window fills area", testMasterStackSingleWindowFillsArea),
    ("masterStack two windows master + stack column", testMasterStackTwoWindowsMasterBetterThanCrisscross),
    ("masterStack three windows stack as rows", testMasterStackThreeWindowsStackAsRows),
    ("masterStack slot preserved across retile", testMasterStackSlotPreservedAcrossRetile),
    ("masterStack master is first window", testMasterStackMasterIsFirstWindow),
    ("masterStack remove window succeeds", testMasterStackRemoveWindowSucceeds),
    ("columns get equal width/height", testColumnsGetEqualWidth),
    ("columns split adjusts with count", testColumnsSplitAdjustsWithCount),
    ("applyPreset empty clears tree", testApplyPresetEmptyClearsTree),
    // Per-display layout state
    ("LayoutState defaults to no overrides", testLayoutStateDefaultsToNoOverrides),
    ("LayoutState override resolution and clear", testLayoutStateOverrideResolutionAndClear),
    ("LayoutState prune drops unplugged displays", testLayoutStatePruneDropsUnpluggedDisplays),
    ("LayoutState store round-trip", testLayoutStateStoreRoundTrip),
    ("LayoutState store missing and corrupt files", testLayoutStateStoreMissingAndCorruptFiles),
    ("LayoutState survives daemon-style reload", testLayoutStateSurvivesDaemonStyleReload),
    ("LayoutState round-trips full state", testLayoutStateRoundTripsFullState),
    ("LayoutState old file still decodes", testLayoutStateOldFileStillDecodes),
    ("LayoutState setSplitStates empty removes entry", testLayoutStateSetSplitStatesEmptyRemovesEntry),
    // Split ratio persistence
    ("capture/apply ratios round-trip preserves geometry", testCaptureApplyRatiosRoundTripPreservesGeometry),
    ("applySplitState keeps surviving splits across adds", testApplySplitStateKeepsSurvivingSplitsAcrossAdds),
    ("applySplitState ignores unknown keys", testApplySplitStateIgnoresUnknownKeys),
    // Hotkey model
    ("Hotkey defaults carry documented combos", testHotkeyDefaultsCarryDocumentedCombos),
    ("Hotkey normalizedFlags aliases + order", testHotkeyNormalizedFlagsAliasesAndOrder),
    ("Hotkey merge keeps defaults without overrides", testHotkeyMergeKeepsDefaultsWithoutOverrides),
    ("Hotkey merge ignores no-modifier override", testHotkeyMergeIgnoresNoModifierOverride),
    ("Hotkey merge override adds combo and keeps aliases", testHotkeyMergeOverrideAddsComboAndKeepsAliases),
    ("Hotkey merge override frees only the claimed key", testHotkeyMergeOverrideFreesOnlyTheClaimedKey),
    ("Hotkey merge active combos list", testHotkeyMergeActiveCombos),
    ("Hotkey merge preserves unknown actions", testHotkeyMergePreservesUnknownAction),
    ("Hotkey key symbols", testHotkeyKeySymbols),
    ("Hotkey display uses canonical modifier order", testHotkeyDisplayUsesCanonicalModifierOrder),
    ("Hotkey canonical actions cover defaults", testHotkeyCanonicalActionsCoverDefaults),
    ("Hotkey conflict: none for free combo", testHotkeyConflictNoneForFreeCombo),
    ("Hotkey conflict: exact combo is refused", testHotkeyConflictExactComboIsRefused),
    ("Hotkey conflict: same key, other modifiers is free", testHotkeyConflictIgnoresSameKeyDifferentModifiers),
    ("Hotkey conflict: flags system shortcut", testHotkeyConflictFlagsSystemShortcut),
    // Update model
    ("Version compare accepts alphanumeric components", testVersionCompareAcceptsAlphanumericComponents),
    ("Version compare handles shorter forms", testVersionCompareShorterForms),
    ("Appcast parse returns newer release", testAppcastParseReturnsNewer),
    ("Appcast parse nil when older or equal", testAppcastParseNilWhenOlderOrEqual),
    ("Appcast parse throws on malformed data", testAppcastParseThrowsOnMalformedData),
    ("Update signature rejects tampering and foreign keys", testUpdateSignature),
    ("Embedded update key is valid", testEmbeddedUpdateKeyIsValid),
    ("Update package must match signed size and sha256", testUpdatePackageChecks),
    ("Menu bar glyph ink matches Apple metrics", testMenuBarGlyphInkMatchesAppleMetrics),
    ("Status item is not wider than the glyph it shows", testStatusItemIsNotWiderThanTheGlyphItDisplays),
    ("Menu bar glyph is a template with 1x and 2x reps", testMenuBarGlyphIsTemplateWithBothScales),
    ("Menu bar glyph gutters survive 1x rasterisation", testMenuBarGlyphGapsSurviveRasterisation),
    ("Glyph proportions hold across canvas sizes", testGlyphProportionsHoldAcrossCanvasSizes),
    ("Malformed config JSON reports a reason", testMalformedConfigJSONReportsReason),
    ("Type mismatch in config names the key", testTypeMismatchReportsOffendingKey),
    ("Valid config JSON reports no error", testValidConfigJSONReportsNoError),
    ("Config error record round-trips through its file", testConfigErrorRecordRoundTripsThroughFile),
    ("Onboarding rows are fixed and link to the right panes", testOnboardingRowsAreFixedAndLinkToSettingsPanes),
    ("Onboarding status text covers granted, denied and unknown", testOnboardingStatusTextForEveryGrantState),
    ("Onboarding row carries the probed status", testOnboardingRowCarriesProbedStatus),
    ("Onboarding summary covers each combination", testOnboardingSummaryCombinations),
    ("First-launch flag gates automatic onboarding", testFirstLaunchFlagGatesAutomaticOnboarding),
    ("KeyBinding modifiers match exactly", testKeyBindingModifiersMatchExactly),
    ("Default hotkey combos are unique", testHotkeyDefaultCombosAreUnique),
    ("Hotkey merge keeps same key with other modifiers", testHotkeyMergeKeepsSameKeyWithOtherModifiers),
    ("Neighbor lookup finds adjacent windows", testNeighborFindsAdjacentWindows),
    ("Swap exchanges tiles and focus follows", testSwapExchangesTilesAndFocusFollows),
    ("Swap survives a tree rebuild", testSwapSurvivesRebuild),
    ("Balance gives equal shares", testBalanceGivesEqualShares),
    ("Mouse resize moves the bordering split", testMoveEdgesResizesBorderingSplit),
    ("Window lookup by point", testWindowAtPoint),
    ("Drag gesture classification", testDragGestureClassification),
    ("Window order round-trips through state.json", testLayoutStateWindowOrderRoundTrips),
]


// MARK: - Menu bar glyph metrics

/// Measures the ink inside a rendered `NSImage` representation, in points.
/// Deliberately goes through the real `NSImage` reps rather than re-drawing:
/// the regression this guards against was in the rep rasterisation path.
func renderedInk(of image: NSImage, pointSize: CGFloat, scale: Int) -> (box: CGRect, coverage: Double)? {
    let pixels = Int(pointSize * CGFloat(scale))
    guard let rep = image.representations.first(where: { $0.pixelsWide == pixels }),
          let cg = rep.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    var bytes = [UInt8](repeating: 0, count: pixels * pixels * 4)
    guard let context = CGContext(data: &bytes, width: pixels, height: pixels,
                                  bitsPerComponent: 8, bytesPerRow: pixels * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.draw(cg, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))

    var minX = pixels, maxX = -1, minY = pixels, maxY = -1, lit = 0
    for y in 0..<pixels {
        for x in 0..<pixels where bytes[(y * pixels + x) * 4 + 3] > 128 {
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
            lit += 1
        }
    }
    guard maxX >= 0 else { return nil }
    let unit = CGFloat(scale)
    return (CGRect(x: CGFloat(minX) / unit, y: CGFloat(pixels - maxY - 1) / unit,
                   width: CGFloat(maxX - minX + 1) / unit, height: CGFloat(maxY - minY + 1) / unit),
            Double(lit) / Double(pixels * pixels))
}

/// The glyph used to be rasterised 1:1 into a 2x buffer, so the status item
/// showed a 6 pt smudge in the bottom-left corner of an 18 pt canvas instead of
/// a 15 pt glyph. These tests pin the optical metrics so that cannot regress.
func testMenuBarGlyphInkMatchesAppleMetrics() throws {
    guard let measured = renderedInk(of: TesseraMenuIcon.statusImage(), pointSize: 18, scale: 2) else {
        throw TestError.assertionFailed("glyph produced no ink")
    }
    let ink = TesseraGlyphInk(box: measured.box, coverage: measured.coverage)
    try assert(abs(ink.box.height - 13) < 0.5,
               "expected ~13 pt of ink, got \(ink.box.height)")
    try assert(abs(ink.box.width - 13) < 0.5,
               "expected ~13 pt of ink width, got \(ink.box.width)")
    try assert(ink.box.minX > 1.0 && ink.box.maxX < 17.0,
               "ink not horizontally centred: \(ink.box)")
    try assert(ink.box.minY > 1.0 && ink.box.maxY < 17.0,
               "ink not vertically centred: \(ink.box)")
    try assert(ink.coverage > 0.30 && ink.coverage < 0.38,
               "ink coverage \(ink.coverage) is off a 2x2 filled block")
}

func testStatusItemIsNotWiderThanTheGlyphItDisplays() throws {
    // A status item narrower than its image makes AppKit scale the image down,
    // which would quietly undo the optical sizing.
    try assert(TesseraMenuIcon.statusItemLength >= TesseraMenuIcon.statusItemCanvas,
               "status item length \(TesseraMenuIcon.statusItemLength) is narrower than the "
               + "\(TesseraMenuIcon.statusItemCanvas) pt canvas")
    guard let ink = renderedInk(of: TesseraMenuIcon.statusImage(),
                                pointSize: TesseraMenuIcon.statusItemCanvas, scale: 2) else {
        throw TestError.assertionFailed("glyph produced no ink")
    }
    try assert(ink.box.width <= TesseraMenuIcon.statusItemLength,
               "ink \(ink.box.width) pt is wider than the \(TesseraMenuIcon.statusItemLength) pt item")
    let air = (TesseraMenuIcon.statusItemLength - ink.box.width) / 2
    try assert(air <= 3.0, "\(air) pt of dead space either side of the glyph")
}

func testMenuBarGlyphIsTemplateWithBothScales() throws {
    let image = TesseraMenuIcon.statusImage()
    try assert(image.isTemplate, "status glyph must be a template image")
    let widths = Set(image.representations.map(\.pixelsWide))
    try assert(widths.contains(18), "missing 1x representation: \(widths.sorted())")
    try assert(widths.contains(36), "missing 2x representation: \(widths.sorted())")
}

func testMenuBarGlyphGapsSurviveRasterisation() throws {
    // 1 pt gutters antialiased shut at 1x, turning four tiles into one solid
    // square; the horizontal and vertical gutters must stay clear at 1x.
    let canvas: CGFloat = 18
    let pixels = Int(canvas)
    var bytes = [UInt8](repeating: 0, count: pixels * pixels * 4)
    guard let context = CGContext(data: &bytes, width: pixels, height: pixels,
                                  bitsPerComponent: 8, bytesPerRow: pixels * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw TestError.assertionFailed("could not rasterise glyph") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    TesseraMenuIcon.drawTiles(in: NSRect(x: 0, y: 0, width: canvas, height: canvas),
                              metrics: .menuBar, color: .black)
    NSGraphicsContext.restoreGraphicsState()

    func isInk(_ x: Int, _ y: Int) -> Bool {
        bytes[(y * pixels + x) * 4 + 3] > 128
    }
    let centre = pixels / 2
    // Walk the vertical gutter above the centre: it must be blank for >= 1.5 pt.
    var clearRun = 0
    var bestRun = 0
    for y in stride(from: centre + 1, to: 0, by: -1) {
        if isInk(centre, y) { break }
        clearRun += 1
        bestRun = max(bestRun, clearRun)
    }
    try assert(Double(bestRun) >= 1.5, "vertical gutter only \(bestRun) px clear at 1x")
    clearRun = 0
    bestRun = 0
    for x in stride(from: centre + 1, to: 0, by: -1) {
        if isInk(x, centre) { break }
        clearRun += 1
        bestRun = max(bestRun, clearRun)
    }
    try assert(Double(bestRun) >= 1.5, "horizontal gutter only \(bestRun) px clear at 1x")
}

func testGlyphProportionsHoldAcrossCanvasSizes() throws {
    guard let menu = renderedInk(of: TesseraMenuIcon.statusImage(), pointSize: 18, scale: 2),
          let header = renderedInk(of: TesseraMenuIcon.settingsHeaderImage(), pointSize: 40, scale: 2) else {
        throw TestError.assertionFailed("glyph produced no ink")
    }
    let menuFraction = menu.box.height / 18
    let headerFraction = header.box.height / 40
    try assert(abs(menuFraction - headerFraction) < 0.02,
               "menu bar \(menuFraction) and header \(headerFraction) glyphs differ in proportion")
    try assert(!TesseraMenuIcon.settingsHeaderImage().isTemplate,
               "the Settings header glyph is decorative, not a template")
}

var passed = 0
var failed: [(String, Error)] = []

for (name, testFn) in tests {
    do {
        try testFn()
        passed += 1
        print("  ✅ \(name)")
    } catch {
        failed.append((name, error))
        print("  ❌ \(name)")
        print("     \(error)")
    }
}

print("\n═══════════════════════════════════════")
print("  \(passed)/\(tests.count) passed", terminator: "")
if !failed.isEmpty {
    print(", \(failed.count) failed", terminator: "")
}
print()
print("═══════════════════════════════════════")

if !failed.isEmpty {
    exit(1)
}
