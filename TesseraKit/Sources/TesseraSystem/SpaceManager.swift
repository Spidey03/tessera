import AppKit
import CoreGraphics
import Foundation

// Private but long-stable window server queries. They only read. macOS offers no
// public way to number Spaces, and refuses to let an app move another app's
// windows between them.
@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopyManagedDisplaySpaces")
private func CGSCopyManagedDisplaySpaces(_ connection: Int32) -> Unmanaged<CFArray>?
@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_ connection: Int32, _ mask: Int32, _ windows: CFArray) -> Unmanaged<CFArray>?

/// The macOS Spaces of one display, in Mission Control order. Native fullscreen
/// apps are not included.
public struct DisplaySpaces: Equatable, Sendable {
    public var ids: [Int]
    /// Nil while a native fullscreen app is showing.
    public var current: Int?
    /// How many Spaces come before these in macOS's "Desktop N" numbering, which
    /// counts across displays.
    public var desktopOffset: Int

    public init(ids: [Int], current: Int?, desktopOffset: Int = 0) {
        self.ids = ids
        self.current = current
        self.desktopOffset = desktopOffset
    }

    /// Stands in when the window server does not answer: one Space.
    public static let unknown = DisplaySpaces(ids: [0], current: 0)
}

public enum SpaceManager {
    public static func spaces(on displayID: CGDirectDisplayID) -> DisplaySpaces {
        guard let displays = CGSCopyManagedDisplaySpaces(CGSMainConnectionID())?.takeRetainedValue() as? [[String: Any]],
              let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return .unknown }
        return parse(displays, displayUUID: CFUUIDCreateString(nil, uuid) as String) ?? .unknown
    }

    static func parse(_ displays: [[String: Any]], displayUUID: String) -> DisplaySpaces? {
        var offset = 0
        for display in displays {
            let spaces = display["Spaces"] as? [[String: Any]] ?? []
            // Type 0 is an ordinary desktop.
            let ids = spaces.filter { $0["type"] as? Int == 0 }.compactMap { $0["ManagedSpaceID"] as? Int }
            let name = display["Display Identifier"] as? String
            // "Main" when displays do not have separate Spaces.
            if name == displayUUID || name == "Main" {
                guard !ids.isEmpty else { return nil }
                let current = (display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int
                return DisplaySpaces(ids: ids, current: current.flatMap { ids.contains($0) ? $0 : nil },
                                     desktopOffset: offset)
            }
            offset += ids.count
        }
        return nil
    }

    /// The Spaces showing now, one per display. Nil when unknown.
    static func visibleSpaces() -> Set<Int>? {
        guard let displays = CGSCopyManagedDisplaySpaces(CGSMainConnectionID())?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let ids = displays.compactMap { ($0["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int }
        return ids.isEmpty ? nil : Set(ids)
    }

    /// The Spaces a window is on; empty when unknown.
    public static func spaces(ofWindow number: CGWindowID) -> [Int] {
        let windows = [NSNumber(value: number)] as CFArray
        return CGSCopySpacesForWindows(CGSMainConnectionID(), 7, windows)?.takeRetainedValue() as? [Int] ?? []
    }

    /// Show another Space by pressing macOS's own shortcut for it: "Switch to
    /// Desktop N" if enabled, else "Move left/right a space" as often as needed.
    public static func show(_ space: Int, in spaces: DisplaySpaces) {
        guard let target = spaces.ids.firstIndex(of: space) else { return }
        if let shortcut = systemShortcut(id: 118 + spaces.desktopOffset + target) {
            press(shortcut)
            return
        }
        guard let current = spaces.current.flatMap(spaces.ids.firstIndex(of:)) else { return }
        // Control + arrow; arrow keys carry the fn flag.
        let fallback: (left: Shortcut, right: Shortcut) = ((123, 0x840000), (124, 0x840000))
        let step = target < current ? systemShortcut(id: 79) ?? fallback.left : systemShortcut(id: 81) ?? fallback.right
        for _ in 0..<abs(target - current) { press(step) }
    }

    private typealias Shortcut = (keyCode: CGKeyCode, flags: UInt64)

    /// A shortcut from System Settings → Keyboard, if it is on.
    private static func systemShortcut(id: Int) -> Shortcut? {
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)
        guard let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any],
              let entry = all[String(id)] as? [String: Any],
              (entry["enabled"] as? NSNumber)?.boolValue == true,
              let parameters = (entry["value"] as? [String: Any])?["parameters"] as? [NSNumber],
              parameters.count == 3 else { return nil }
        return (parameters[1].uint16Value, parameters[2].uint64Value)
    }

    private static func press(_ shortcut: Shortcut) {
        // A private source, so the ⌘⌥ the user is still holding do not mix in.
        let source = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: isDown)
            event?.flags = CGEventFlags(rawValue: shortcut.flags)
            event?.post(tap: .cgSessionEventTap)
        }
    }
}
