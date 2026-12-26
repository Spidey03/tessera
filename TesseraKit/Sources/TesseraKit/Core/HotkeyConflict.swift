import Foundation

/// Why claiming a combo is a problem: another action already uses it, and/or
/// it collides with a macOS system shortcut.
public struct HotkeyConflict: Equatable, Sendable {
    /// Display form (e.g. `"⌘Space"`) of a known macOS system shortcut that
    /// the combo matches exactly, if any.
    public var systemShortcut: String?
    /// The existing binding of a *different* action that uses exactly this
    /// combo (same key code and modifier set). When set, the claim must be
    /// refused rather than applied.
    public var refusedBy: HotkeyBinding?

    public init(systemShortcut: String? = nil, refusedBy: HotkeyBinding? = nil) {
        self.systemShortcut = systemShortcut
        self.refusedBy = refusedBy
    }

    public var isEmpty: Bool { systemShortcut == nil && refusedBy == nil }
}

public enum HotkeyConflicts {
    /// Well-known macOS shortcuts that a user is likely to collide with.
    /// Matched on exact key code and exact modifier set.
    public static let systemShortcuts: [HotkeyBinding] = [
        HotkeyBinding(action: "", keyCode: 49, flags: ["cmd"]),          // Space (Spotlight)
        HotkeyBinding(action: "", keyCode: 48, flags: ["cmd"]),          // Tab (app switcher)
        HotkeyBinding(action: "", keyCode: 12, flags: ["cmd"]),          // Q
        HotkeyBinding(action: "", keyCode: 13, flags: ["cmd"]),          // W
        HotkeyBinding(action: "", keyCode: 4, flags: ["cmd"]),           // H
        HotkeyBinding(action: "", keyCode: 46, flags: ["cmd"]),          // M
        HotkeyBinding(action: "", keyCode: 43, flags: ["cmd"]),          // Comma (Preferences)
        HotkeyBinding(action: "", keyCode: 20, flags: ["cmd", "shift"]), // 3 (screenshot)
        HotkeyBinding(action: "", keyCode: 21, flags: ["cmd", "shift"]), // 4 (screenshot area)
        HotkeyBinding(action: "", keyCode: 23, flags: ["cmd", "shift"]), // 5 (screenshot menu)
    ]

    /// Checks a proposed binding of `action` to `keyCode` + `flags` against
    /// `bindings` (the currently resolved set, e.g. `HotkeyBindings.merge` output).
    ///
    /// The same key under other modifiers is a separate hotkey, not a conflict
    /// (matching `HotkeyBindings.merge`). Pure: does not modify `bindings`.
    public static func check(action: String,
                             keyCode: UInt16,
                             flags: [String],
                             mode: HotkeyMode = .main,
                             against bindings: [HotkeyBinding]) -> HotkeyConflict {
        let normalized = Set(HotkeyBindings.normalizedFlags(flags))
        let exact = bindings.first {
            $0.mode == mode && $0.keyCode == keyCode && $0.action != action
                && Set(HotkeyBindings.normalizedFlags($0.flags)) == normalized
        }
        let system = systemShortcuts.first {
            $0.keyCode == keyCode && Set($0.flags) == normalized
        }?.display

        return HotkeyConflict(systemShortcut: system, refusedBy: exact)
    }
}
