import AppKit
import ApplicationServices
import Foundation

/// Private but long-stable HIServices symbol: maps an AX window element to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

public struct WindowDiscovery {

    public static func allWindows() -> [MacWindow] {
        let apps = runningApps()
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var onScreenIDs = onScreenWindowNumbers()
        // While macOS slides between Spaces, windows of both count as on screen.
        if let visible = SpaceManager.visibleSpaces() {
            onScreenIDs = onScreenIDs?.filter { number in
                let spaces = SpaceManager.spaces(ofWindow: number)
                return spaces.isEmpty || !visible.isDisjoint(with: spaces)
            }
        }
        return apps.flatMap { windows(of: $0, frontmostPID: frontmostPID, onScreenIDs: onScreenIDs) }
    }

    /// Window numbers the window server currently shows: windows on the active
    /// Space of each display. Windows on other Spaces and windows of hidden apps
    /// are absent. Reading window numbers needs no Screen Recording permission.
    /// Nil when the query fails, meaning "unknown".
    public static func onScreenWindowNumbers() -> Set<CGWindowID>? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let ids = info.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
        return ids.isEmpty ? nil : Set(ids)
    }

    /// The focused window of the app in front, by window number.
    public static func focusedWindowNumber() -> CGWindowID? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let focused: AXUIElement? = getAttr(element: AXUIElementCreateApplication(app.processIdentifier),
                                            key: kAXFocusedWindowAttribute)
        return focused.flatMap(windowNumber)
    }

    /// Every window that exists, shown or not. Nil when the query fails.
    public static func existingWindowNumbers() -> Set<CGWindowID>? {
        guard let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]],
              !info.isEmpty else { return nil }
        return Set(info.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    public static func runningApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    public static func windows(of app: NSRunningApplication, frontmostPID: pid_t? = nil,
                               onScreenIDs: Set<CGWindowID>? = nil) -> [MacWindow] {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        guard let windowList: [AXUIElement] = getAttr(element: appElement, key: kAXWindowsAttribute) else {
            return []
        }

        let focusedWindow: AXUIElement? = getAttr(element: appElement, key: kAXFocusedWindowAttribute)

        return windowList.compactMap { win in
            let title: String = getAttr(element: win, key: kAXTitleAttribute) ?? ""
            let role: String? = getAttr(element: win, key: kAXRoleAttribute)
            let subrole: String? = getAttr(element: win, key: kAXSubroleAttribute)
            let minimized: Bool = getAttr(element: win, key: kAXMinimizedAttribute) ?? true
            let fullScreen: Bool = getAttr(element: win, key: "AXFullScreen") ?? false
            let isFocused: Bool = focusedWindow.map { CFEqual(win, $0) } ?? false

            let number = windowNumber(of: win)

            guard let position = getPosition(element: win),
                  let size = getSize(element: win) else {
                return nil
            }

            let isGloballyFocused: Bool
            if let frontmostPID {
                isGloballyFocused = (app.processIdentifier == frontmostPID) && isFocused
            } else {
                isGloballyFocused = false
            }

            return MacWindow(
                windowRef: win,
                appPID: app.processIdentifier,
                appName: app.localizedName ?? "(unknown)",
                bundleID: app.bundleIdentifier,
                title: title,
                role: role,
                subrole: subrole,
                position: position,
                size: size,
                isFocused: isFocused,
                isGloballyFocused: isGloballyFocused,
                isMinimized: minimized,
                windowNumber: number,
                isFullScreen: fullScreen,
                isOnScreen: WindowFilter.isOnScreen(windowNumber: number, onScreenIDs: onScreenIDs)
            )
        }
        .filter { !$0.isMinimized }
    }

    // MARK: - AX attribute helpers

    private static func windowNumber(of element: AXUIElement) -> CGWindowID? {
        var number: CGWindowID = 0
        guard _AXUIElementGetWindow(element, &number) == .success, number != 0 else { return nil }
        return number
    }

    private static func getAttr<T>(element: AXUIElement, key: String) -> T? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, key as CFString, &value)
        guard result == .success, let val = value else { return nil }
        return val as? T
    }

    private static func getPosition(element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value)
        guard result == .success, let val = value else { return nil }
        let axVal = val as! AXValue
        var point = CGPoint.zero
        guard AXValueGetValue(axVal, .cgPoint, &point) else { return nil }
        return point
    }

    private static func getSize(element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value)
        guard result == .success, let val = value else { return nil }
        let axVal = val as! AXValue
        var size = CGSize.zero
        guard AXValueGetValue(axVal, .cgSize, &size) else { return nil }
        return size
    }
}
