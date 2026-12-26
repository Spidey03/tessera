import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import TesseraKit
import TesseraSystem

final class Daemon: @unchecked Sendable {
    var tiler: Tiler
    var hotkeys: [HotkeyBinding] {
        didSet { hotkeyDispatcher = HotkeyDispatcher(bindings: ConfigLoader.keyBindings(from: hotkeys)) }
    }
    /// Matches key presses and tracks the active mode.
    fileprivate var hotkeyDispatcher: HotkeyDispatcher
    let observer: WindowObserver

    /// Retained observer token for the DistributedNotificationCenter command channel.
    private var ipcObserver: NSObjectProtocol?
    /// Retained signal sources for graceful SIGTERM (kill, launchctl stop) and
    /// SIGINT (Ctrl-C) handling.
    private var signalSources: [DispatchSourceSignal] = []

    /// Persistent BSP workspace state per display
    var currentWorkspaces: [CGDirectDisplayID: Workspace] = [:]
    /// Persistent window mapping per display
    var currentMappers: [CGDirectDisplayID: WindowMapper] = [:]
    /// Cooldown flag to suppress spurious re-tiles from transient windows created during resize
    private var recentlyTiled = false
    /// Incremented by each cooldown, so an older one ending early cannot lift a
    /// newer one.
    private var cooldownGeneration = 0
    /// Consecutive re-tiles started by the cooldown re-check; see `maxCooldownRetiles`.
    private var cooldownRetiles = 0
    /// Windows that keep changing size after every tile would otherwise re-tile
    /// forever. Any other trigger (hotkey, window opened, drag) resets the count.
    private static let maxCooldownRetiles = 3
    /// A display change arrived during a cooldown and still needs a re-tile.
    private var screensChangePending = false
    /// The event tap, kept so it can be re-enabled when macOS disables it.
    fileprivate var eventTap: CFMachPort?
    /// Floaters already given their initial position (`splitIdentity`). They are
    /// placed once and then belong to the user.
    private var placedFloaterIDs: Set<String> = []
    /// Windows on each display kept out of the BSP tree by the last tile (`MacWindow.id`).
    private var currentFloatedIDs: [CGDirectDisplayID: Set<String>] = [:]
    /// Float frames saved by the previous run. Each is used once, for the first
    /// window that matches it.
    private var savedFloatRects: [String: FloatRect]
    /// Whether window order and split sizes from the previous run were applied.
    private var didRestoreLayout = false
    /// A mouse button was down when a window change came in: the user is
    /// dragging, and the change is handled once they let go.
    private var dragPending = false
    /// `waitForMouseUp` is polling.
    private var isWaitingForMouseUp = false
    /// Incremented to cancel glides still in flight.
    private var animationGeneration = 0
    /// ID of the window currently in fullscreen mode, if any (nil = not in fullscreen)
    private var fullscreenWindowID: String? = nil
    /// Frame of every tileable window after the last tile, keyed on
    /// `splitIdentity`. Skips no-op auto-tiles and tells what a drag changed.
    private var lastFrames: [String: CGRect] = [:]
    /// The parked windows themselves, by `splitIdentity`. Kept because discovery
    /// does not return minimized windows, or those of an app that is busy.
    var parkedWindows: [String: MacWindow] = [:]
    /// Until then, an app coming to the front is a side effect of a workspace
    /// switch or of an app going away, not the user asking for that app.
    var followSuspendedUntil: Date = .distantPast
    /// The Space each display was on when last looked at.
    var lastSpaces: [CGDirectDisplayID: Int] = [:]
    /// A virtual workspace to show once its Space is reached.
    var pendingWorkspace: (space: Int, id: WorkspaceID, focusing: String?)?
    /// Counts focus changes made by workspace switches, to drop outdated retries.
    var focusRequest = 0
    /// See `activeEmptyDisplayID`.
    var emptyDisplayID: CGDirectDisplayID?
    /// Takes the keyboard on empty workspaces. Created in `run`.
    var keyboardSink: KeyboardSink?
    /// Last state sent to the menu app.
    private var publishedState: DaemonState?
    /// Where per-display layout overrides are persisted (state.json).
    private let layoutStateURL: URL

    init(tiler: Tiler, hotkeys: [HotkeyBinding], layoutStateURL: URL = ConfigLoader.statePath) {
        self.tiler = tiler
        self.hotkeys = hotkeys
        self.hotkeyDispatcher = HotkeyDispatcher(bindings: ConfigLoader.keyBindings(from: hotkeys))
        self.observer = WindowObserver(debounce: 0.05, dragDebounce: 0.25)
        self.layoutStateURL = layoutStateURL
        self.savedFloatRects = tiler.layoutState.floatRects
    }

    func run() {
        let pid = ProcessInfo.processInfo.processIdentifier
        print("Daemon PID: \(pid)")
        print("AX trusted: \(AXIsProcessTrusted())")
        print()

        MainActor.assumeIsolated {
            // No Dock icon. Only the keyboard sink needs an application object.
            NSApplication.shared.setActivationPolicy(.accessory)
            let sink = KeyboardSink()
            // ⌘Tab to the app that was already in front activates nothing, but
            // it does take the keyboard back.
            sink.onRelease = { [weak self] in self?.followActivatedApp() }
            keyboardSink = sink
        }

        _ = checkPermissions()

        if let tap = createEventTap(), CFMachPortIsValid(tap) {
            eventTap = tap
            print("Event tap created successfully.")
            let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .defaultMode)
            print("Run loop source added.")
        } else {
            print("⚠️  Event tap unavailable — running WITHOUT hotkeys (IPC only).")
            print("    Grant Input Monitoring to enable hotkeys; grant Accessibility to tile windows.")
            print("    Grant in System Settings → Privacy & Security if the launchd-spawned daemon lacks them.")
        }

        installSignalHandler()
        startIPCLifecycle()

        // Set up the auto-tile callback with suppression
        observer.onChange = { [weak self] in self?.handleObservedChange() }
        // Re-tile when display configuration changes (hotplug, resolution, arrangement)
        observer.onScreensChanged = { [weak self] in
            guard let self else { return }
            guard !recentlyTiled else {
                screensChangePending = true
                return
            }
            print("[screens] display configuration changed — re-tiling")
            self.updateWorkspacesForScreens()
            self.tileWithSuppression()
        }
        observer.onSpaceChanged = { [weak self] in self?.handleSpaceChange() }
        for display in ScreenManager.displays {
            lastSpaces[display.id] = SpaceManager.spaces(on: display.id).current
        }
        observer.onAppActivated = { [weak self] in self?.followActivatedApp() }
        observer.onAppLeft = { [weak self] in self?.followSuspendedUntil = Date().addingTimeInterval(0.5) }
        observer.start()
        print("AX observer started.")

        // Auto-tile on startup
        let initialWindows = tiler.filterWindows(WindowDiscovery.allWindows())
        if !initialWindows.isEmpty {
            print("[startup] \(initialWindows.count) windows found — auto-tiling")
            tileWithSuppression()
        }

        print()
        print("Tessera daemon running.")
        for action in HotkeyBindings.canonicalActions {
            let combos = HotkeyBindings.activeCombos(hotkeys, action: action)
            if !combos.isEmpty { print("  \(combos.joined(separator: " / ")) — \(action)") }
        }
        print("Listening for keyDown events...")

        MainActor.assumeIsolated { NSApplication.shared.run() }
    }

    // MARK: - IPC (DistributedNotificationCenter)

    /// Register a command listener, write the PID file, and announce the daemon
    /// so the TesseraMenu status item can detect it.
    private func startIPCLifecycle() {
        let nc = DistributedNotificationCenter.default()
        ipcObserver = nc.addObserver(forName: .tesseraCommand, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            guard let action = note.userInfo?["action"] as? String else { return }
            switch action {
            // Between the menu app and the daemon only, so not in `handleAction`.
            case "reportState":
                self.publishState(force: true)
            case "pauseHotkeys":
                self.hotkeyDispatcher.pausedUntil = Date().addingTimeInterval(HotkeyRecording.timeout)
            case "resumeHotkeys":
                self.hotkeyDispatcher.pausedUntil = .distantPast
            default:
                print("[ipc] command: \(action)")
                self.handleAction(action)
            }
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Tessera")
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try? "\(pid)".write(to: appSupport.appendingPathComponent("daemon.pid"), atomically: true, encoding: .utf8)
        nc.post(name: .tesseraDaemonDidStart, object: nil, userInfo: ["pid": pid])
        print("IPC: listening on 'TesseraDaemonCommand' (pid \(pid))")
    }

    /// Announce shutdown and remove the PID file. Called on quit or SIGTERM.
    private func stopIPCLifecycle() {
        DistributedNotificationCenter.default().post(
            name: .tesseraDaemonDidQuit,
            object: nil,
            userInfo: ["pid": ProcessInfo.processInfo.processIdentifier]
        )
        let pidFile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Tessera/daemon.pid")
        try? FileManager.default.removeItem(at: pidFile)
    }

    /// Quit cleanly on SIGTERM and Ctrl-C, so parked windows are put back.
    private func installSignalHandler() {
        signalSources = [SIGTERM, SIGINT].map { number in
            // Otherwise the default action ends the process before the source fires.
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                print("[signal] \(number == SIGTERM ? "SIGTERM" : "SIGINT") received — quitting")
                self?.handleAction("quit")
            }
            source.resume()
            return source
        }
    }

    /// Tell the menu app which mode and workspace are active, if that changed.
    func publishState(force: Bool = false) {
        let workspace = activeDisplayID().flatMap(shownWorkspaceNumber(on:))
        let state = DaemonState(mode: hotkeyDispatcher.mode, workspace: workspace)
        guard force || state != publishedState else { return }
        publishedState = state
        DistributedNotificationCenter.default().postNotificationName(
            .tesseraDaemonStateDidChange, object: nil, userInfo: state.userInfo, deliverImmediately: true)
    }

    /// Central action dispatch. Called from the event tap (hotkeys) and from
    /// the IPC command channel. Main-thread only — tiling state lives there.
    func handleAction(_ action: String) {
        cooldownRetiles = 0
        switch action {
        case "tile":
            print("[tile] starting...")
            tiler.autoFloated = [] // explicit request: give every window another chance
            tileWithSuppression()
            print("[tile] done")
        case "focusLeft", "focus-left":
            focus(.left)
        case "focusRight", "focus-right":
            focus(.right)
        case "focusUp":
            focus(.up)
        case "focusDown":
            focus(.down)
        case "cycleNext":
            cycleFocus(forward: true)
        case "cyclePrev":
            cycleFocus(forward: false)
        case "swapLeft":
            swapWindow(.left)
        case "swapRight":
            swapWindow(.right)
        case "swapUp":
            swapWindow(.up)
        case "swapDown":
            swapWindow(.down)
        case "toggleFloat":
            toggleFloat()
        case "balance":
            balance()
        case "moveToNextDisplay":
            moveToNextDisplay()
        case "remove":
            removeFocused()
        case "fullscreen":
            toggleFullscreen()
        case "toggleSplit", "toggle-split", "toggleSplitDirection":
            toggleSplitDirection()
        case "resizeGrow", "resize-grow", "resizeSplit":
            resizeSplit(delta: tiler.config.splitResizeStep)
        case "resizeShrink", "resize-shrink":
            resizeSplit(delta: -tiler.config.splitResizeStep)
        case "cycleLayout", "cycle-layout":
            cycleLayout()
        case "resizeNarrower":
            resizeFocused(.vertical, grow: false)
        case "resizeWider":
            resizeFocused(.vertical, grow: true)
        case "resizeShorter":
            resizeFocused(.horizontal, grow: false)
        case "resizeTaller":
            resizeFocused(.horizontal, grow: true)
        case "previousWorkspace":
            switchToPreviousWorkspace()
        case let action where VirtualWorkspaces.number(in: action, prefix: "workspace") != nil:
            switchWorkspace(to: VirtualWorkspaces.number(in: action, prefix: "workspace")!)
        case let action where VirtualWorkspaces.number(in: action, prefix: "moveToWorkspace") != nil:
            moveFocusedWindow(toWorkspace: VirtualWorkspaces.number(in: action, prefix: "moveToWorkspace")!)
        case let action where HotkeyMode.target(of: action) != nil:
            hotkeyDispatcher.mode = HotkeyMode.target(of: action)!
            publishState()
        case let action where action.hasPrefix("setLayout:"):
            setLayout(String(action.dropFirst("setLayout:".count)))
        case "reload", "reloadConfig":
            reloadConfig()
        case "quit":
            print("[quit] Quitting Tessera daemon.")
            unparkAllWindows()
            stopIPCLifecycle()
            exit(0)
        default:
            print("[dispatch] unknown action: \(action)")
        }
    }

    /// Re-read config.json, swap the tiler + hotkey bindings, and re-tile
    /// everything. Window order, split sizes and floated windows are kept.
    /// Used by the menu bar app's "Reload config".
    func reloadConfig() {
        print("[reload] reloading config from disk")
        let loaded = ConfigLoader.load()
        let layoutState = LayoutStateStore.load(from: layoutStateURL)
        let old = tiler
        tiler = Tiler(config: loaded.tesseraConfig, layoutState: layoutState)
        tiler.floatOverrides = old.floatOverrides
        tiler.workspaces = old.workspaces
        hotkeys = loaded.hotkeys
        print("[reload] config reloaded — re-tiling (persisted layout overrides kept)")
        tileWithSuppression()
    }

    // MARK: - Reacting to window changes

    /// Frames of every tileable window right now, keyed on `splitIdentity`.
    private func currentFrames() -> [String: CGRect] {
        Dictionary(tiler.filterWindows(WindowDiscovery.allWindows()).map { ($0.splitIdentity, $0.frame.integral) },
                   uniquingKeysWith: { first, _ in first })
    }

    /// A window was created, closed, moved, resized, shown or hidden. Re-tile if
    /// that changed anything, treating mouse drags as instructions: dropping a
    /// window on another swaps them, dragging an edge resizes the split.
    private func handleObservedChange(afterCooldown: Bool = false) {
        // Never move windows under a pressed mouse button. Look again shortly.
        if CGEventSource.buttonState(.combinedSessionState, button: .left) {
            dragPending = true
            if !isWaitingForMouseUp { waitForMouseUp() }
            return
        }
        guard !recentlyTiled else { return } // re-checked when the cooldown ends

        let wasDragging = dragPending
            || CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDragged) < 1
        dragPending = false

        let frames = currentFrames()
        guard frames != lastFrames else {
            print("[auto-tile] tileable windows unchanged — skipping")
            return
        }
        let sameWindows = Set(frames.keys) == Set(lastFrames.keys)

        if sameWindows, wasDragging {
            applyDrag(from: lastFrames, to: frames)
        } else if sameWindows, fullscreenWindowID != nil {
            // The resize we made ourselves when entering ⌘⌥F. Re-tiling here
            // would throw the window straight back out of fullscreen.
            lastFrames = frames
            return
        } else if sameWindows, afterCooldown {
            cooldownRetiles += 1
            guard cooldownRetiles <= Self.maxCooldownRetiles else {
                print("[auto-tile] windows still changing after \(Self.maxCooldownRetiles) re-tiles — leaving them")
                lastFrames = frames
                return
            }
        }
        if !afterCooldown || !sameWindows || wasDragging { cooldownRetiles = 0 }

        print("[auto-tile] windows changed\(afterCooldown ? " during cooldown" : "") — tiling")
        let closed = lastFrames.first { frames[$0.key] == nil }?.value
        tileWithSuppression()
        if let closed, let display = ScreenManager.display(containing: closed) {
            refocusIfParkedWindowHasFocus(on: display.id)
        }
    }

    private func waitForMouseUp() {
        isWaitingForMouseUp = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            if CGEventSource.buttonState(.combinedSessionState, button: .left) {
                self.waitForMouseUp()
            } else {
                self.isWaitingForMouseUp = false
                self.handleObservedChange()
            }
        }
    }

    /// Update the tree for a finished drag of one tiled window; the caller
    /// re-tiles. Dropping a window on another display needs nothing here:
    /// tiling assigns windows to the display they are on.
    private func applyDrag(from old: [String: CGRect], to new: [String: CGRect]) {
        let changed = new.filter { old[$0.key] != $0.value }
        guard changed.count == 1, let (identity, frame) = changed.first, let oldFrame = old[identity] else { return }

        for (displayID, mapper) in currentMappers {
            guard let window = mapper.allWindows.first(where: { $0.splitIdentity == identity }),
                  let ws = currentWorkspaces[displayID],
                  ws.contains(id: window.id) else { continue }

            switch DragGesture.classify(from: Rect(oldFrame), to: Rect(frame)) {
            case .move:
                guard let cursor = CGEvent(source: nil)?.location,
                      let target = ws.windowID(atX: cursor.x, y: cursor.y),
                      ws.swapWindows(window.id, target) else { return }
                print("[drag] swapped \(window.appName) with the window it was dropped on")
            case let .resize(left, right, top, bottom):
                if ws.moveEdges(of: window.id, left: left, right: right, top: top, bottom: bottom) {
                    print("[drag] resized splits around \(window.appName)")
                }
            case nil:
                break
            }
            return
        }
    }

    // MARK: - Tiling

    /// Tile while suppressing AX notifications to avoid loops.
    /// Saves per-display workspace + mapper state for subsequent focus/remove operations.
    ///
    /// - Parameter glideAll: animate every window that moves, not just the ones
    ///   the trigger nominates.
    /// - Parameter restoring: layouts for displays that just switched workspace,
    ///   used instead of the layout they had until now. Nothing glides then.
    func tileWithSuppression(glideAll: Bool = false, restoring: [CGDirectDisplayID: WorkspaceMemory] = [:]) {
        observer.isSuppressed = true
        animationGeneration += 1

        // Snapshot the window set *before* the tile so the trigger can be
        // inferred by diffing (see TileTriggerAnalyzer): a window appearing or
        // disappearing is what distinguishes an insert/remove from a relayout.
        //
        // Keyed on stableID, never MacWindow.id: id is the AXUIElement pointer
        // and is rebuilt on every discovery pass, so the same window would
        // change id between tiles and every relayout would look like a
        // full remove+insert.
        let previousWindowIDs = Set(currentMappers.values.flatMap { $0.allWindows.map(\.stableID) })

        let results: [CGDirectDisplayID: DisplayTileResult]
        if didRestoreLayout {
            results = tiler.tileAllWindows(
                previousOrderKeys: previousLayoutOrderKeys().merging(restoring.mapValues(\.order)) { $1 },
                previousSplitStates: previousSplitStatesByDisplay().merging(restoring.mapValues(\.splitStates)) { $1 })
        } else {
            // First tile of this run: rebuild the previous run's layout. Window
            // numbers do not outlive a restart, so state.json is title-based.
            let displayIDs = ScreenManager.displays.map(\.id)
            let saved = tiler.layoutState
            results = tiler.tileAllWindows(
                previousOrderKeys: displayIDs.reduce(into: [:]) { $0[$1] = saved.windowOrder(for: $1) },
                previousSplitStates: displayIDs.reduce(into: [:]) { $0[$1] = saved.splitStates(for: $1) },
                identity: { $0.stableID })
            didRestoreLayout = !results.isEmpty
        }

        let analysis = TileTriggerAnalyzer.analyze(
            previous: previousWindowIDs,
            current: Set(results.values.flatMap { $0.mapper.allWindows.map(\.stableID) })
        )
        if animationDebugEnabled {
            print("[animate] trigger=\(analysis.trigger.rawValue) inserted=\(analysis.inserted.count) removed=\(analysis.removed.count) animated=\(analysis.animated.count)")
        }

        // Replace per-display state. A display with nothing to tile has no entry,
        // so focus and split actions never act on windows that are gone.
        currentWorkspaces = results.mapValues(\.workspace)
        currentMappers = results.mapValues(\.mapper)
        currentFloatedIDs = results.mapValues(\.floatedIDs)
        for result in results.values {
            for id in result.newlyFloated {
                if let win = result.mapper.window(withID: id) { tiler.autoFloated.insert(win.splitIdentity) }
            }
        }

        var animatedTargetCount = 0
        for (displayID, result) in results {
            placeNewFloaters(displayID: displayID, newlyFloated: result.newlyFloated)
            guard let mapper = currentMappers[displayID] else { continue }

            guard !result.animationTargets.isEmpty else { continue }

            // Only the windows the trigger nominates glide; everything else
            // lands this frame.
            //
            // `analysis.animated` is keyed on stableID while `animationTargets`
            // is keyed on MacWindow.id, so bridge the two identity spaces via
            // this display's windows rather than intersecting the sets
            // directly.
            let nominatedIDs = Set(result.mapper.allWindows
                .filter { restoring.isEmpty && (glideAll || analysis.animated.contains($0.stableID)) }
                .map(\.id))
            animatedTargetCount += placeWindows(
                displayID: displayID,
                mapper: mapper,
                targets: result.animationTargets,
                animatedIDs: nominatedIDs
            )
        }
        if motionAllowed, animatedTargetCount == 0, analysis.trigger != .relayout, analysis.trigger != .initial {
            print("[tile] instant placement: motion disabled or nothing to glide on display")
        }
        // After placing floaters, so their saved frames are where they ended up.
        persistEffectiveState()

        observer.isSuppressed = false
        subscribeAllWindows()
        fullscreenWindowID = nil
        // Refresh so subsequent auto-tiles can diff accurately
        lastFrames = currentFrames()

        // Prevent spurious re-tiles from transient windows created during resize.
        // Must outlast animation + AX debounce interval + notification delivery window.
        // Must outlast the slowest window, which under a stagger is the *last*
        // one to start — using animationDuration alone would clear the cooldown
        // while the tail of the animation is still in flight.
        holdCooldown(animatedWindowCount: animatedTargetCount)
        // A window opened on the empty workspace.
        if let emptyDisplayID, currentMappers[emptyDisplayID] != nil { releaseKeyboard() }
        publishState()
    }

    /// The layout and focus of the workspace a display is showing, to restore
    /// when the user comes back to it.
    func workspaceMemory(of displayID: CGDirectDisplayID) -> WorkspaceMemory {
        let focused = currentMappers[displayID].flatMap { mapper in
            (findFocusedMapperWindow(in: mapper) ?? currentWorkspaces[displayID]?.focusedWindowID)
                .flatMap { mapper.window(withID: $0)?.splitIdentity }
        }
        return WorkspaceMemory(order: previousLayoutOrderKeys()[displayID] ?? [],
                               splitStates: previousSplitStatesByDisplay()[displayID] ?? [:],
                               focused: focused)
    }

    /// Each display's current layout order: for every tiled
    /// window in layout order, its `splitIdentity`, so a title change does not
    /// cost a window its slot. Used to preserve tile slots across re-tiles.
    private func previousLayoutOrderKeys() -> [CGDirectDisplayID: [String]] {
        var keys: [CGDirectDisplayID: [String]] = [:]
        for (displayID, workspace) in currentWorkspaces {
            guard let mapper = currentMappers[displayID] else { continue }
            keys[displayID] = workspace.getLayout().compactMap { window, _ in
                mapper.window(withID: window.id)?.splitIdentity
            }
        }
        return keys
    }

    /// Each display's current split ratios, so re-tiles keep surviving splits'
    /// weights (see `Workspace.captureSplitState`).
    private func previousSplitStatesByDisplay() -> [CGDirectDisplayID: [String: SplitState]] {
        currentWorkspaces.reduce(into: [:]) { result, entry in
            // Re-key onto stable identities: `MacWindow.id` is the AXUIElement
            // pointer and is rebuilt every discovery pass, so a state left keyed
            // on it would never match the tree the next tile builds.
            guard let mapper = currentMappers[entry.key] else { return }
            result[entry.key] = mapper.stabilizeSplitStates(entry.value.captureSplitState())
        }
    }

    /// Persist each display's window order and split sizes, and absolute float
    /// frames, to state.json — but only when something actually changed, so idle
    /// re-tiles don't churn the file.
    private func persistEffectiveState() {
        var state = tiler.layoutState
        state.prune(liveDisplayIDs: Set(ScreenManager.displays.map(\.id)))
        var floatRects: [String: FloatRect] = [:]
        for (displayID, workspace) in currentWorkspaces {
            guard let mapper = currentMappers[displayID] else { continue }
            // state.json outlives the process, so it names windows by title-based
            // identity: window numbers are not valid after a relaunch.
            state.setSplitStates(mapper.stabilizeSplitStates(workspace.captureSplitState(), identity: { $0.stableID }),
                                 for: displayID)
            state.setWindowOrder(workspace.getLayout().compactMap { mapper.window(withID: $0.0.id)?.stableID },
                                 for: displayID)
            for win in mapper.allWindows where currentFloatedIDs[displayID]?.contains(win.id) == true {
                let displayNumber = ScreenManager.display(containing: win.frame)?.id ?? displayID
                floatRects[floaterKey(for: win)] = FloatRect(x: win.position.x, y: win.position.y,
                                                             width: win.size.width, height: win.size.height,
                                                             displayID: displayNumber)
            }
        }
        state.setFloatRects(floatRects)
        guard state != tiler.layoutState else { return }
        tiler.layoutState = state
        persistLayoutState()
    }

    /// Stable identity for a floating window's saved frame.
    private func floaterKey(for win: MacWindow) -> String {
        win.stableID
    }

    /// Logged once so Reduce Motion does not print on every keystroke tile.
    private var didLogReduceMotion = false

    /// Whether windows are permitted to glide at all this tile.
    ///
    /// Reduce Motion wins over `animationEnabled`: a window manager that
    /// slides windows around regardless has not respected a user who asked for
    /// less motion. Read per tile, not cached, so toggling the setting in
    /// System Settings takes effect immediately.
    private var motionAllowed: Bool {
        guard tiler.config.animationEnabled else { return false }
        if AccessibilityPreferences.reduceMotion {
            if !didLogReduceMotion {
                didLogReduceMotion = true
                print("[animate] Reduce Motion is on - placing windows instantly")
            }
            return false
        }
        return true
    }

    private func animationTiming() -> AnimationTiming {
        return AnimationTiming(duration: tiler.config.animationDuration,
                               stagger: tiler.config.animationStagger,
                               steps: tiler.config.animationSteps)
    }

    /// Opt-in frame timing, for verifying vsync alignment without screen
    /// recording: TESSERA_ANIMATION_DEBUG=1.
    private var animationDebugEnabled: Bool {
        return ProcessInfo.processInfo.environment["TESSERA_ANIMATION_DEBUG"] == "1"
    }

    /// Places `targets` on a display: the windows in `animatedIDs` glide, the
    /// rest land this frame. Reduce Motion collapses the animated set to empty,
    /// so the whole tile becomes instant.
    ///
    /// Every animated placement goes through here, so there is a single place to change when placement
    /// starts interpolating full rects rather than origins.
    ///
    /// - Parameter animatedIDs: keyed on `MacWindow.id`, the same space as
    ///   `targets`. Callers holding stable identities must bridge first.
    /// - Returns: how many windows actually glided, for the cooldown maths.
    @discardableResult
    private func placeWindows(
        displayID: CGDirectDisplayID,
        mapper: WindowMapper,
        targets: [String: CGPoint],
        animatedIDs: Set<String>
    ) -> Int {
        guard !targets.isEmpty else { return 0 }

        let animatedTargets = motionAllowed && !animatedIDs.isEmpty
            ? targets.filter { animatedIDs.contains($0.key) }
            : [:]
        let instantTargets = targets.filter { !animatedTargets.keys.contains($0.key) }

        if !instantTargets.isEmpty {
            placeInstantly(displayID: displayID, targets: instantTargets)
        }
        guard !animatedTargets.isEmpty else { return 0 }

        let startPositions = mapper.allWindows
            .filter { animatedTargets.keys.contains($0.id) }
            .reduce(into: [String: CGPoint]()) { $0[$1.id] = $1.position }
        animateWindows(displayID: displayID, targets: animatedTargets, startPositions: startPositions,
                       curve: tiler.config.animationCurve,
                       timing: animationTiming())
        return animatedTargets.count
    }

    /// Put windows at their target origins within one frame and sync the cached
    /// positions. Used for every window the trigger did not nominate to glide,
    /// and for all of them when motion is off.
    private func placeInstantly(displayID: CGDirectDisplayID, targets: [String: CGPoint]) {
        guard !targets.isEmpty, var mapper = currentMappers[displayID] else { return }
        for (id, pos) in targets {
            guard let macWin = mapper.window(withID: id) else { continue }
            var pt = pos
            if let axValue = AXValueCreate(.cgPoint, &pt) {
                AXUIElementSetAttributeValue(macWin.windowRef, kAXPositionAttribute as CFString, axValue)
            }
        }
        mapper.updatePositions(targets)
        currentMappers[displayID] = mapper
    }

    /// Glide the nominated windows to their targets.
    ///
    /// Each window gets its own step schedule offset by `timing.stagger`, so a
    /// stagger is a delay cascade rather than a slower shared clock. The curve
    /// is sampled uniformly in time and evaluated per step.
    private func animateWindows(displayID: CGDirectDisplayID,
                                targets: [String: CGPoint],
                                startPositions: [String: CGPoint],
                                curve: AnimationCurve,
                                timing: AnimationTiming) {
        guard !targets.isEmpty else { return }
        let interval = timing.duration / Double(timing.steps)
        let generation = animationGeneration
        // Deterministic order, so the stagger does not reshuffle between runs
        // the way Dictionary key order would.
        let orderedIDs = targets.keys.sorted()
        print("[animate] sliding \(targets.count) window(s) on display \(displayID) - \(curve.rawValue), \(timing.steps) steps over \(Int(timing.duration * 1000))ms, stagger \(Int(timing.stagger * 1000))ms")

        var lastScheduled: TimeInterval = 0
        for (index, id) in orderedIDs.enumerated() {
            guard let targetPos = targets[id] else { continue }
            let startPos = startPositions[id] ?? targetPos
            let startOffset = timing.startOffset(index: index)

            for i in 1...timing.steps {
                let eased = curve.value(at: Double(i) / Double(timing.steps))
                let delay = startOffset + interval * Double(i)
                lastScheduled = max(lastScheduled, delay)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.animationGeneration == generation,
                          let macWin = self.currentMappers[displayID]?.window(withID: id) else { return }
                    var pt = CGPoint(x: startPos.x + (targetPos.x - startPos.x) * eased,
                                     y: startPos.y + (targetPos.y - startPos.y) * eased)
                    if let axValue = AXValueCreate(.cgPoint, &pt) {
                        AXUIElementSetAttributeValue(macWin.windowRef, kAXPositionAttribute as CFString, axValue)
                    }
                }
            }
        }

        // One finalisation for the whole animation, at the moment the *last*
        // window lands (which under a stagger is not the longest window but
        // the latest-starting one): snap exact targets, sync the mapper cache,
        // and refresh the known frames so a settled tile does not immediately
        // re-tile itself.
        let settle = max(lastScheduled, timing.settleTime(windowCount: orderedIDs.count))
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [weak self] in
            guard let self, self.animationGeneration == generation else { return }
            self.placeInstantly(displayID: displayID, targets: targets)
            self.lastFrames = self.currentFrames()
        }
        if animationDebugEnabled {
            print("[animate] settle at \(Int(settle * 1000))ms for \(targets.count) window(s), interval \(Int(interval * 1000))ms")
        }
    }

    /// Give floaters seen for the first time their starting position: where they
    /// were in the previous run, else centered if they were auto-floated or are
    /// listed in `floatingApps`, else wherever they already are.
    private func placeNewFloaters(displayID: CGDirectDisplayID, newlyFloated: Set<String>) {
        guard var mapper = currentMappers[displayID],
              let floatedIDs = currentFloatedIDs[displayID],
              let screenRect = ScreenManager.display(byID: displayID)?.rect else { return }
        let centeredApps = Set(tiler.config.floatingAppIDs)
        var staggerIndex = 0
        for win in mapper.allWindows.filter({ floatedIDs.contains($0.id) }).sorted(by: { $0.splitIdentity < $1.splitIdentity }) {
            guard placedFloaterIDs.insert(win.splitIdentity).inserted,
                  tiler.floatOverrides[win.splitIdentity] == nil else { continue }
            if let savedRect = restorableFloatRect(for: win) {
                mapper.place(id: win.id, rect: savedRect)
            } else if newlyFloated.contains(win.id) || win.bundleID.map(centeredApps.contains) == true
                        // Left parked by a daemon that did not quit cleanly.
                        || ScreenManager.display(containing: win.frame) == nil {
                mapper.centerOnScreen(id: win.id, screenRect: screenRect, staggerIndex: staggerIndex)
                staggerIndex += 1
            }
        }
        currentMappers[displayID] = mapper
    }

    /// The saved float frame for `win`, if it still lands on a live display.
    /// Restoring a stored position is what lets floaters reappear where the
    /// user left them after a restart; anything off-screen (monitor changed)
    /// falls through to the default center-on-screen behavior.
    private func restorableFloatRect(for win: MacWindow) -> Rect? {
        guard let saved = savedFloatRects.removeValue(forKey: floaterKey(for: win)) else { return nil }
        let slack: Double = 2
        let insideAny = ScreenManager.displays.contains { display in
            let r = display.rect
            return saved.x >= r.x - slack && saved.y >= r.y - slack
                && saved.x + saved.width <= r.x + r.width + slack
                && saved.y + saved.height <= r.y + r.height + slack
        }
        return insideAny ? saved.rect : nil
    }

    // MARK: - Window notification subscription

    /// Subscribe all windows to destroyed notifications; subscribe tiled windows
    /// to moved/resized so drags trigger a re-tile. Floaters only get destroyed.
    private func subscribeAllWindows() {
        for (displayID, mapper) in currentMappers {
            let tiledIDs = Set(currentWorkspaces[displayID]?.getLayout().map { $0.0.id } ?? [])
            for win in mapper.allWindows {
                observer.subscribeToDestroyed(element: win.windowRef, forPID: win.appPID)
                if tiledIDs.contains(win.id) {
                    observer.subscribeToWindow(element: win.windowRef, forPID: win.appPID)
                }
            }
        }
    }

    // MARK: - Active display resolution

    /// The display whose BSP tree contains the currently focused window.
    /// Falls back to the main display when nothing is focused.
    func activeDisplayID() -> CGDirectDisplayID? {
        if let displayID = activeEmptyDisplayID() { return displayID }
        for (id, mapper) in currentMappers where findFocusedMapperWindow(in: mapper) != nil {
            return id
        }
        return ScreenManager.mainDisplayID
    }

    func screenRect(for displayID: CGDirectDisplayID) -> Rect {
        ScreenManager.display(byID: displayID)?.rect
            ?? Rect(x: 0, y: 0, width: 1920, height: 1080)
    }

    // MARK: - Focus navigation

    /// Re-checks AX at this moment to find the truly focused window in the mapper.
    /// `mapper.focusedWindow` is stale because `isGloballyFocused` is captured at tile time.
    private func findFocusedMapperWindow(in mapper: WindowMapper) -> String? {
        guard let frontAppPID = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let appElement = AXUIElementCreateApplication(frontAppPID)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
              let focusedAX = focusedRef as! AXUIElement? else { return nil }
        return mapper.allWindows.first { win in
            win.appPID == frontAppPID && CFEqual(win.windowRef, focusedAX)
        }?.id
    }

    /// The active display's tree and mapper, with the tree's focus synced to the
    /// window that really has it (a click or ⌘Tab moves focus without telling
    /// the tree). `focusedID` may be a floating window; nil when no managed
    /// window is focused.
    func activeContext(_ tag: String) -> (displayID: CGDirectDisplayID, ws: Workspace, mapper: WindowMapper, focusedID: String?)? {
        guard let displayID = activeDisplayID(),
              let ws = currentWorkspaces[displayID],
              let mapper = currentMappers[displayID] else {
            print("[\(tag)] nothing tiled on the active display")
            return nil
        }
        let focusedID = findFocusedMapperWindow(in: mapper)
        if let focusedID, ws.contains(id: focusedID) { ws.focusWindow(id: focusedID) }
        return (displayID, ws, mapper, focusedID)
    }

    /// `activeContext`, but only when the focused window is tiled.
    private func tiledContext(_ tag: String) -> (displayID: CGDirectDisplayID, ws: Workspace, focusedID: String)? {
        guard let context = activeContext(tag) else { return nil }
        guard let focusedID = context.focusedID, context.ws.contains(id: focusedID) else {
            print("[\(tag)] the focused window is not tiled")
            return nil
        }
        return (context.displayID, context.ws, focusedID)
    }

    func focus(_ direction: Direction) {
        guard let (_, ws, mapper, _) = activeContext("focus") else { return }
        guard ws.focus(direction), let id = ws.focusedWindowID else {
            print("[focus] no window \(direction.rawValue)")
            return
        }
        if !mapper.focusWindow(id: id) { print("[focus] failed to focus window") }
    }

    func cycleFocus(forward: Bool) {
        guard let (_, ws, mapper, _) = activeContext("focus") else { return }
        guard forward ? ws.cycleNext() : ws.cyclePrev(), let id = ws.focusedWindowID else {
            print("[focus] no other window to cycle to")
            return
        }
        if !mapper.focusWindow(id: id) { print("[focus] failed to focus window") }
    }

    // MARK: - Rearranging

    /// Exchange the focused window with its neighbour in `direction`.
    func swapWindow(_ direction: Direction) {
        guard let (displayID, ws, focusedID) = tiledContext("swap") else { return }
        guard let neighbor = ws.neighborID(of: focusedID, direction: direction),
              ws.swapWindows(focusedID, neighbor) else {
            print("[swap] no window \(direction.rawValue)")
            return
        }
        applyTreeChange(displayID: displayID)
        print("[swap] swapped \(direction.rawValue) on display \(displayID)")
    }

    /// Even out split sizes on the active display.
    func balance() {
        guard let (displayID, ws, _, _) = activeContext("balance") else { return }
        guard ws.balance() else {
            print("[balance] needs bsp mode and at least two tiled windows")
            return
        }
        applyTreeChange(displayID: displayID)
        print("[balance] balanced display \(displayID)")
    }

    /// Float the focused window, or tile it if it is floating.
    func toggleFloat() {
        guard let (_, ws, _, focusedID) = activeContext("float"), let focusedID else {
            print("[float] no managed window is focused")
            return
        }
        setFloating(ws.contains(id: focusedID), windowID: focusedID)
    }

    /// Take the focused window out of the layout. It stays where it is, and
    /// stays out until `toggleFloat` puts it back.
    func removeFocused() {
        guard let (_, _, focusedID) = tiledContext("remove") else { return }
        setFloating(true, windowID: focusedID)
    }

    private func setFloating(_ floating: Bool, windowID: String) {
        guard let window = currentMappers.values.lazy.compactMap({ $0.window(withID: windowID) }).first else { return }
        tiler.floatOverrides[window.splitIdentity] = floating
        tiler.autoFloated.remove(window.splitIdentity)
        print("[float] \(window.appName): \(floating ? "floating" : "tiled")")
        tileWithSuppression(glideAll: true)
    }

    /// Move the focused window to the next display and tile it there.
    func moveToNextDisplay() {
        guard let (displayID, _, mapper, focusedID) = activeContext("display"),
              let focusedID, var window = mapper.window(withID: focusedID) else { return }
        let displays = ScreenManager.displays
        guard displays.count > 1, let index = displays.firstIndex(where: { $0.id == displayID }) else {
            print("[display] no other display")
            return
        }
        let target = displays[(index + 1) % displays.count]
        // Tiling assigns a window to the display holding its center.
        let size = window.actualSize() ?? window.size
        window.setPosition(CGPoint(x: target.rect.x + (target.rect.width - size.width) / 2,
                                   y: target.rect.y + (target.rect.height - size.height) / 2))
        print("[display] moved \(window.appName) to \(target.name)")
        tileWithSuppression()
    }

    // MARK: - Cooldown

    /// Suppress observer-driven auto-tiles for the length of an animation plus
    /// the AX debounce window, then re-check once for changes that landed inside
    /// it.
    private func holdCooldown(animatedWindowCount: Int) {
        let cooldown = animationTiming().cooldownTime(windowCount: animatedWindowCount)
        recentlyTiled = true
        cooldownGeneration += 1
        let generation = cooldownGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + cooldown) { [weak self] in
            guard let self, self.cooldownGeneration == generation else { return }
            self.recentlyTiled = false
            if self.screensChangePending {
                self.screensChangePending = false
                print("[screens] display configuration changed during cooldown — re-tiling")
                self.updateWorkspacesForScreens()
                self.tileWithSuppression()
                return
            }
            self.handleObservedChange(afterCooldown: true)
        }
    }

    // MARK: - Layout presets

    /// Cycle the layout mode of the ACTIVE display (bsp → masterStack →
    /// columns → bsp), persist the override, and re-tile every display with
    /// the new geometry. Other displays keep their own mode.
    func cycleLayout() {
        guard let displayID = activeDisplayID() else { print("[layout] no displays — tile first"); return }
        let next = tiler.layoutMode(for: displayID).next()
        tiler.layoutState.setMode(next, for: displayID)
        tiler.autoFloated = [] // tiles have new sizes; windows may fit now
        persistLayoutState()
        print("[layout] display \(displayID): switching to '\(next.rawValue)'")
        tileWithSuppression()
    }

    /// Switch the ACTIVE display to a specific layout mode by name
    /// ("bsp", "masterStack", "columns") and re-tile. Unknown names are
    /// rejected; the override persists for the next run.
    func setLayout(_ raw: String) {
        guard let mode = LayoutMode(rawValue: raw) else {
            print("[layout] unknown layout '\(raw)' — expected bsp, masterStack or columns")
            return
        }
        guard let displayID = activeDisplayID() else { print("[layout] no displays — tile first"); return }
        tiler.layoutState.setMode(mode, for: displayID)
        tiler.autoFloated = [] // tiles have new sizes; windows may fit now
        persistLayoutState()
        print("[layout] display \(displayID): switching to '\(mode.rawValue)'")
        tileWithSuppression()
    }

    /// Write the current per-display overrides to state.json (pruned of
    /// displays that are no longer connected), so layouts survive restarts.
    private func persistLayoutState() {
        var state = tiler.layoutState
        state.prune(liveDisplayIDs: Set(ScreenManager.displays.map(\.id)))
        do {
            try LayoutStateStore.save(state, to: layoutStateURL)
            print("[layout] state persisted to \(layoutStateURL.path)")
        } catch {
            print("[layout] WARNING: failed to save layout state: \(error)")
        }
    }

    func toggleSplitDirection() {
        guard let (displayID, ws, _) = tiledContext("split") else { return }
        guard tiler.layoutMode(for: displayID) == .bsp else {
            print("[split] toggle is only supported in bsp mode (current: \(tiler.layoutMode(for: displayID).rawValue))")
            return
        }
        guard ws.toggleSplitDirection() else {
            print("[split] focused window has no parent split — nothing to toggle")
            return
        }
        applyTreeChange(displayID: displayID)
        print("[split] toggled on display \(displayID)")
    }

    /// Nudge the focused split ratio. Positive `delta` grows the focused
    /// window's share (see `Workspace.resizeSplit`). Mirrors the toggle path.
    func resizeSplit(delta: Double) {
        guard let (displayID, ws, _) = tiledContext("split") else { return }
        guard tiler.layoutMode(for: displayID) == .bsp else {
            print("[split] resize is only supported in bsp mode (current: \(tiler.layoutMode(for: displayID).rawValue))")
            return
        }
        guard ws.resizeSplit(delta: delta) else {
            print("[split] focused window has no parent split — nothing to resize")
            return
        }
        applyTreeChange(displayID: displayID)
        print("[split] resized split by \(delta) on display \(displayID)")
    }

    /// Change the focused window's width (`.vertical`) or height by half a
    /// `splitResizeStep` of the screen: small, because the key can be held.
    func resizeFocused(_ axis: SplitType, grow: Bool) {
        guard let (displayID, ws, focusedID) = tiledContext("resize") else { return }
        let rect = screenRect(for: displayID)
        let step = tiler.config.splitResizeStep / 2 * (axis == .vertical ? rect.width : rect.height)
        guard ws.resizeWindow(focusedID, axis: axis, by: grow ? step : -step) else {
            print("[resize] needs bsp mode and a window beside this one")
            return
        }
        applyTreeChange(displayID: displayID)
    }

    /// After a workspace tree mutation, recompute the layout and place the windows.
    private func applyTreeChange(displayID: CGDirectDisplayID) {
        guard let ws = currentWorkspaces[displayID], var mapper = currentMappers[displayID] else { return }
        observer.isSuppressed = true
        animationGeneration += 1

        let layout = ws.getLayout()
        let screenRect = screenRect(for: displayID)
        let (targets, _) = mapper.computeLayout(layout, screenRect: screenRect,
                                                overflowThreshold: tiler.config.autoFloatOverflowThreshold)
        currentMappers[displayID] = mapper

        // A tree mutation (split toggle, split resize) is a relayout: the same
        // windows land on different tiles, so the hybrid policy places them
        // instantly instead of gliding. That is also where an AX-driven
        // animation reads worst, because every pane resizes at once.
        placeInstantly(displayID: displayID, targets: targets)
        persistEffectiveState()
        lastFrames = currentFrames()
        observer.isSuppressed = false
        fullscreenWindowID = nil
        // Apps may finish resizing after the notifications above were ignored.
        holdCooldown(animatedWindowCount: 0)
    }

    func toggleFullscreen() {
        guard let displayID = activeDisplayID() else { print("[fullscreen] no displays — tile first"); return }
        guard let ws = currentWorkspaces[displayID] else { print("[fullscreen] no workspace — tile first"); return }
        guard var mapper = currentMappers[displayID] else { print("[fullscreen] no mapper — tile first"); return }

        // Exit fullscreen
        if let fsID = fullscreenWindowID {
            fullscreenWindowID = nil
            let stillExists = ws.getLayout().contains { $0.0.id == fsID }
            if stillExists {
                print("[fullscreen] exiting — restoring tile position")
                applyTreeChange(displayID: displayID)
                return
            }
            print("[fullscreen] stale fullscreen window gone — entering fresh")
        }

        // Enter fullscreen
        guard let focusedID = findFocusedMapperWindow(in: mapper) else { print("[fullscreen] no focused window"); return }
        guard mapper.window(withID: focusedID) != nil else { print("[fullscreen] focused window not in mapper"); return }

        let sr = screenRect(for: displayID)
        mapper.setWindowFrame(id: focusedID, position: CGPoint(x: sr.x, y: sr.y), size: CGSize(width: sr.width, height: sr.height))
        currentMappers[displayID] = mapper
        fullscreenWindowID = focusedID
        lastFrames = currentFrames()
        print("[fullscreen] ✓ \(focusedID)")
    }

    // MARK: - Permissions

    private func checkPermissions() -> Bool {
        var ok = true

        print("Event flag values: cmd=\(CGEventFlags.maskCommand.rawValue) alt=\(CGEventFlags.maskAlternate.rawValue) shift=\(CGEventFlags.maskShift.rawValue) ctrl=\(CGEventFlags.maskControl.rawValue) nonCoalesced=\(CGEventFlags.maskNonCoalesced.rawValue) numericPad=\(CGEventFlags.maskNumericPad.rawValue)")

        if !AXIsProcessTrusted() {
            print("⚠️  Accessibility permissions required.")
            print("   Grant access: System Settings → Privacy & Security → Accessibility")
            print("   Add 'TesseraDaemon', or your Terminal, and enable the checkbox.")
            print()
            // Pop the system prompt so the user can grant with a click.
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            ok = false
        }

        let eventMask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        let dummyTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: CGEventTapOptions(rawValue: 0)!,
            eventsOfInterest: eventMask,
            callback: { _, type, _, _ in
                print("[dummyTap] event type: \(type.rawValue)")
                return nil
            },
            userInfo: nil
        )
        if let tap = dummyTap {
            print("Input Monitoring: granted (dummy tap created)")
            print("Tap is valid: \(CFMachPortIsValid(tap))")
            CFMachPortInvalidate(tap)
        } else {
            print("⚠️  Input Monitoring permissions required.")
            print("   Grant access: System Settings → Privacy & Security → Input Monitoring")
            print("   Add 'TesseraDaemon', or your Terminal, and enable the checkbox.")
            print()
            // Ask macOS to add us to the Input Monitoring allow list (one-click prompt).
            CGRequestListenEventAccess()
            ok = false
        }

        return ok
    }

    // MARK: - Event tap

    private func createEventTap() -> CFMachPort? {
        let eventMask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        print("Creating event tap with mask: \(eventMask)")
        let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: CGEventTapOptions(rawValue: 0)!,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        return tap
    }
}

private let eventTapCallback: CGEventTapCallBack = { proxy, type, event, userInfo in
    // Never log key events here: this callback sees everything the user types.
    let daemon = Unmanaged<Daemon>.fromOpaque(userInfo!).takeUnretainedValue()

    // macOS turns a tap off when a callback is slow (e.g. the main thread is
    // waiting on an unresponsive app). Without this, hotkeys die until restart.
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        print("[event] tap disabled by macOS — re-enabling")
        if let tap = daemon.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
    }

    guard type == .keyDown else {
        return Unmanaged.passUnretained(event)
    }

    let mode = daemon.hotkeyDispatcher.mode
    let outcome = daemon.hotkeyDispatcher.handle(event)
    let modeChanged = daemon.hotkeyDispatcher.mode != mode
    if outcome == .pass { return Unmanaged.passUnretained(event) }

    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        if modeChanged { daemon.publishState() }
        if case let .action(action) = outcome {
            print("[event] hotkey: \(action)")
            daemon.handleAction(action)
        }
    }
    CFRunLoopWakeUp(CFRunLoopGetMain())
    return nil
}

// MARK: - IPC notification names

extension Notification.Name {
    /// Posted by TesseraMenu (or any controller) with userInfo ["action": String].
    static let tesseraCommand = Notification.Name("TesseraDaemonCommand")
    /// Posted by the daemon on successful startup. userInfo: ["pid": Int].
    static let tesseraDaemonDidStart = Notification.Name("TesseraDaemonDidStart")
    /// Posted by the daemon right before it exits (quit hotkey, quit command, SIGTERM).
    static let tesseraDaemonDidQuit = Notification.Name("TesseraDaemonDidQuit")
    /// Posted when the mode or workspace changes. userInfo: `DaemonState`.
    static let tesseraDaemonStateDidChange = Notification.Name(DaemonState.notificationName)
}

private extension Rect {
    init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }
}
