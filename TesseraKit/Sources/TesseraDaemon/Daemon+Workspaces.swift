import AppKit
import ApplicationServices
import TesseraKit
import TesseraSystem

/// Numbered workspaces. The first ones are the display's macOS Spaces and are
/// reached with macOS's own shortcuts. Higher numbers are virtual: they are shown
/// on the current Space, by moving windows in and out of sight.
extension Daemon {
    /// Show workspace `number` on the active display.
    func switchWorkspace(to number: Int) {
        guard let displayID = activeDisplayID() else { return }
        switchWorkspace(to: WorkspaceID(number: number, spaces: SpaceManager.spaces(on: displayID).ids), on: displayID)
    }

    /// Show the workspace the active display showed before this one.
    func switchToPreviousWorkspace() {
        guard let displayID = activeDisplayID() else { return }
        guard let previous = tiler.workspaces.previous(on: displayID) else {
            print("[workspace] no previous workspace on display \(displayID)")
            return
        }
        switchWorkspace(to: previous, on: displayID)
    }

    /// The number of the workspace a display shows; nil on a display that has a
    /// single Space and shows it, which is everyone not using workspaces.
    func shownWorkspaceNumber(on displayID: CGDirectDisplayID) -> Int? {
        let spaces = SpaceManager.spaces(on: displayID)
        guard let current = spaces.current else { return nil }
        let active = tiler.workspaces.active(on: displayID, space: current)
        if spaces.ids.count == 1, active == .space(current), tiler.workspaces.parked.isEmpty { return nil }
        return active.number(spaces: spaces.ids)
    }

    func switchWorkspace(to target: WorkspaceID, on displayID: CGDirectDisplayID, focusing preferred: String? = nil) {
        releaseOrphans()
        let spaces = SpaceManager.spaces(on: displayID)
        guard let number = target.number(spaces: spaces.ids) else { return }

        // The Space to be on. Windows of a virtual workspace stay on the Space
        // they were parked on.
        let destination: Int
        switch target {
        case let .space(id):
            destination = id
        case .virtual:
            destination = tiler.workspaces.parked.lazy
                .filter { $0.value.displayID == displayID && $0.value.workspace == target }
                .compactMap { self.parkedWindows[$0.key]?.windowNumber }
                .compactMap { SpaceManager.spaces(ofWindow: $0).first(where: spaces.ids.contains) }
                .first ?? spaces.current ?? spaces.ids[0]
        }
        if destination != spaces.current {
            print("[workspace] display \(displayID): → \(number), on another Space")
            if case .virtual = target { pendingWorkspace = (destination, target, preferred) }
            releaseKeyboard()
            SpaceManager.show(destination, in: spaces)
            return // continues in handleSpaceChange
        }

        let current = tiler.workspaces.active(on: displayID, space: destination)
        guard target != current else { return }
        print("[workspace] display \(displayID): \(current.number(spaces: spaces.ids) ?? 0) → \(number)")

        stopGliding()
        observer.isSuppressed = true
        let leaving = workspaceMemory(of: displayID)
        let outgoing = tiler.filterWindows(WindowDiscovery.allWindows()).filter {
            ScreenManager.display(containing: $0.frame)?.id == displayID
        }
        // Bring the new windows in first, so the desktop does not flash.
        unpark(tiler.workspaces.activate(target, from: current, on: displayID, leaving: leaving))
        for window in outgoing { park(window, workspace: current, on: displayID) }

        let memory = tiler.workspaces.memory(of: target, on: displayID)
        tileWithSuppression(restoring: [displayID: memory])
        focusWindow(on: displayID, preferring: [preferred, memory.focused])
    }

    /// A display shows another Space: after `switchWorkspace`, a swipe, or macOS
    /// following an app.
    func handleSpaceChange() {
        releaseOrphans()
        var restoring: [CGDirectDisplayID: WorkspaceMemory] = [:]
        for display in ScreenManager.displays {
            guard let space = SpaceManager.spaces(on: display.id).current else { continue }
            guard let old = lastSpaces.updateValue(space, forKey: display.id), old != space else { continue }
            stopGliding()
            let left = tiler.workspaces.active(on: display.id, space: old)
            let leaving = workspaceMemory(of: display.id)
            if case .virtual = left {
                // Leave the old Space showing its own windows again.
                for window in currentMappers[display.id]?.allWindows ?? [] {
                    park(window, workspace: left, on: display.id)
                }
                unpark(tiler.workspaces.activate(.space(old), from: left, on: display.id, leaving: leaving))
            }
            _ = tiler.workspaces.activate(.space(space), from: left, on: display.id, leaving: leaving)
            restoring[display.id] = tiler.workspaces.memory(of: .space(space), on: display.id)
        }
        guard !restoring.isEmpty else { return }
        releaseKeyboard()
        tileWithSuppression(restoring: restoring)

        if let pending = pendingWorkspace,
           let displayID = restoring.keys.first(where: { lastSpaces[$0] == pending.space }) {
            pendingWorkspace = nil
            switchWorkspace(to: pending.id, on: displayID, focusing: pending.focusing)
        }
    }

    /// Send the focused window to workspace `number` of its display. The view
    /// and the focus stay on the current workspace.
    func moveFocusedWindow(toWorkspace number: Int) {
        releaseOrphans()
        guard let (displayID, ws, mapper, focusedID) = activeContext("workspace"),
              let focusedID, let identity = mapper.window(withID: focusedID)?.splitIdentity else { return }
        let spaces = SpaceManager.spaces(on: displayID)
        guard let space = spaces.current else { return }
        let target = WorkspaceID(number: number, spaces: spaces.ids)
        guard target != tiler.workspaces.active(on: displayID, space: space) else { return }
        if case let .space(id) = target, id != space {
            print("[workspace] \(number) is a macOS Space, and macOS does not let apps move windows between Spaces — use Mission Control")
            NSSound.beep()
            return
        }
        // The mapper's copy may predate the user moving a floating window.
        guard let window = WindowDiscovery.allWindows().first(where: { $0.splitIdentity == identity }) else { return }

        let neighbor = Direction.allCases.lazy.compactMap { ws.neighborID(of: focusedID, direction: $0) }.first
        let next = neighbor.flatMap { mapper.window(withID: $0)?.splitIdentity }

        stopGliding()
        observer.isSuppressed = true
        guard park(window, workspace: target, on: displayID) else {
            observer.isSuppressed = false
            print("[workspace] could not move \(window.appName)")
            return
        }
        print("[workspace] moved \(window.appName) to workspace \(number)")
        tileWithSuppression()
        focusWindow(on: displayID, preferring: [next])
    }

    /// An app came to the front. If its focused window is on a workspace that is
    /// not showing (⌘Tab, a Dock click), show that workspace.
    func followActivatedApp() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, Date() >= self.followSuspendedUntil,
                  let (identity, entry) = self.focusedParkedWindow() else { return }
            print("[workspace] following focus to a parked window")
            self.switchWorkspace(to: entry.workspace, on: entry.displayID, focusing: identity)
        }
    }

    /// When a window closes, macOS may focus another window of the same app that
    /// is parked. Keep the keyboard on the workspace the user is looking at.
    func refocusIfParkedWindowHasFocus(on displayID: CGDirectDisplayID) {
        guard focusedParkedWindow() != nil else { return }
        focusWindow(on: displayID, preferring: [])
    }

    /// Displays were added, removed or rearranged.
    func updateWorkspacesForScreens() {
        let displays = ScreenManager.displays
        guard !displays.isEmpty else { return }
        observer.isSuppressed = true
        releaseOrphans()
        // The old corners may be in the middle of a screen now.
        for (identity, entry) in tiler.workspaces.parked {
            guard var window = parkedWindows[identity] else { continue }
            moveToCorner(&window, of: entry.displayID)
        }
    }

    /// Put every parked window back, because nothing else will once the daemon
    /// is gone.
    func unparkAllWindows() {
        unpark(tiler.workspaces.parked)
    }

    /// Bring back windows a previous run left parked. Those on other Spaces, or
    /// minimized, are not discovered yet and wait for a later tile.
    func recoverStrandedWindows() {
        guard !strandedWindows.isEmpty else { return }
        let displays = ScreenManager.displays.map(\.fullRect)
        guard !displays.isEmpty else { return }
        if let existing = WindowDiscovery.existingWindowNumbers() {
            let identities = Set(existing.map(MacWindow.splitIdentity(windowNumber:)))
            strandedWindows = strandedWindows.filter { identities.contains($0.key) }
        }
        for var window in WindowDiscovery.allWindows() {
            let identity = window.splitIdentity
            guard let saved = strandedWindows[identity] else { continue }
            // Put back already, or parked again by this run.
            guard tiler.workspaces.parked[identity] == nil,
                  ParkingSpot.isParked(Rect(window.frame), allDisplays: displays) else {
                strandedWindows[identity] = nil
                continue
            }
            let frame = ParkingSpot.returnFrame(saved.rect, on: screenRect(for: saved.displayID))
            guard window.setPosition(CGPoint(x: frame.x, y: frame.y)) else { continue }
            strandedWindows[identity] = nil
            print("[workspace] recovered \(window.appName), left hidden by the previous run")
        }
    }

    /// Keep state.json up to date on what is parked, for the next run to recover
    /// should this one crash.
    func saveParkedWindows() {
        let frames = strandedWindows.merging(tiler.workspaces.parked.mapValues {
            FloatRect(from: $0.frame, displayID: $0.displayID)
        }) { $1 }
        guard frames != tiler.layoutState.parkedFrames else { return }
        tiler.layoutState.parkedFrames = frames
        persistLayoutState()
    }

    // MARK: - Parking

    /// Drop parked windows that were closed, and bring back the ones that lost
    /// their workspace.
    private func releaseOrphans() {
        if let existing = WindowDiscovery.existingWindowNumbers() {
            tiler.workspaces.forget { identity in
                guard let window = parkedWindows[identity]?.windowNumber else { return true }
                return !existing.contains(window)
            }
        }
        let displays = ScreenManager.displays
        guard !displays.isEmpty else { return }
        unpark(tiler.workspaces.releaseOrphans(spaceCounts: displays.reduce(into: [:]) {
            $0[$1.id] = SpaceManager.spaces(on: $1.id).ids.count
        }))
        parkedWindows = parkedWindows.filter { tiler.workspaces.parked[$0.key] != nil }
    }

    @discardableResult
    private func park(_ window: MacWindow, workspace: WorkspaceID, on displayID: CGDirectDisplayID) -> Bool {
        // Without a window number the only identity is the title. Once that
        // changed, the window could not be found again.
        guard window.windowNumber != nil else { return false }
        var moved = window
        guard moveToCorner(&moved, of: displayID) else { return false }
        parkedWindows[window.splitIdentity] = moved
        tiler.workspaces.park(window.splitIdentity, ParkedWindow(
            displayID: displayID, workspace: workspace,
            frame: Rect(x: window.position.x, y: window.position.y,
                        width: window.size.width, height: window.size.height)))
        return true
    }

    @discardableResult
    private func moveToCorner(_ window: inout MacWindow, of displayID: CGDirectDisplayID) -> Bool {
        let displays = ScreenManager.displays
        guard let display = displays.first(where: { $0.id == displayID }) else { return false }
        let origin = ParkingSpot.origin(width: window.size.width, height: window.size.height,
                                        on: display.rect, allDisplays: displays.map(\.fullRect))
        return window.setPosition(CGPoint(x: origin.x, y: origin.y))
    }

    private func unpark(_ windows: [String: ParkedWindow]) {
        for (identity, entry) in windows {
            guard var window = parkedWindows.removeValue(forKey: identity) else { continue }
            let frame = ParkingSpot.returnFrame(entry.frame, on: screenRect(for: entry.displayID))
            window.setPosition(CGPoint(x: frame.x, y: frame.y))
        }
    }

    // MARK: - Focus

    private func focusedParkedWindow() -> (identity: String, entry: ParkedWindow)? {
        guard let number = WindowDiscovery.focusedWindowNumber() else { return nil }
        let identity = MacWindow.splitIdentity(windowNumber: number)
        return tiler.workspaces.parked[identity].map { (identity, $0) }
    }

    /// Focus the first of `identities` that is on the display, else any window
    /// there. With none, the keyboard sink takes over: otherwise typing would
    /// still go to a window nobody can see.
    private func focusWindow(on displayID: CGDirectDisplayID, preferring identities: [String?]) {
        followSuspendedUntil = Date().addingTimeInterval(0.4)
        focusRequest += 1
        releaseKeyboard()

        let windows = currentMappers[displayID]?.allWindows ?? []
        let preferred = identities.lazy.compactMap { identity in
            windows.first { $0.splitIdentity == identity }
        }.first
        let tiled = currentWorkspaces[displayID]?.focusedWindowID.flatMap { id in windows.first { $0.id == id } }
        if let window = preferred ?? tiled ?? windows.first {
            currentWorkspaces[displayID]?.focusWindow(id: window.id)
            let mapper = WindowMapper(realWindows: [window])
            _ = mapper.focusWindow(id: window.id)
            // The app whose window was just parked sometimes takes the focus
            // back right away.
            let request = focusRequest
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.focusRequest == request, self.focusedParkedWindow() != nil else { return }
                print("[focus] a parked window took the focus back — trying again")
                self.followSuspendedUntil = Date().addingTimeInterval(0.4)
                _ = mapper.focusWindow(id: window.id)
            }
            return
        }
        emptyDisplayID = displayID
        MainActor.assumeIsolated { keyboardSink?.hold() }
    }

    func releaseKeyboard() {
        emptyDisplayID = nil
        MainActor.assumeIsolated { keyboardSink?.release() }
    }

    /// The display showing an empty workspace, while that workspace has the
    /// keyboard.
    func activeEmptyDisplayID() -> CGDirectDisplayID? {
        guard let emptyDisplayID, MainActor.assumeIsolated({ keyboardSink?.isHolding == true }),
              ScreenManager.display(byID: emptyDisplayID) != nil else { return nil }
        return emptyDisplayID
    }
}
