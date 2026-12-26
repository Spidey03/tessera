import Foundation

/// A key combination: virtual key code plus modifier flag names.
public struct HotkeySpec: Codable, Hashable, Sendable {
    public var keyCode: UInt16
    public var flags: [String]

    public init(keyCode: UInt16, flags: [String]) {
        self.keyCode = keyCode
        self.flags = flags
    }
}

/// A single resolved hotkey: the action it triggers plus the combo
/// (keyCode + modifier flag names). Produced by merging config overrides
/// onto the built-in defaults.
public struct HotkeyBinding: Codable, Hashable, Sendable {
    public var action: String
    public var keyCode: UInt16
    public var flags: [String]
    /// The mode this binding is active in.
    public var mode: HotkeyMode

    public init(action: String, keyCode: UInt16, flags: [String], mode: HotkeyMode = .main) {
        self.action = action
        self.keyCode = keyCode
        self.flags = flags
        self.mode = mode
    }

    public var spec: HotkeySpec { HotkeySpec(keyCode: keyCode, flags: flags) }

    public var display: String { spec.display }
}

extension HotkeySpec {
    /// Human-readable combo, e.g. `"⌘⌥⏎"` or `"⌘⌥⇧Q"`.
    public var display: String {
        HotkeyBindings.symbols(for: flags) + HotkeyBindings.keySymbol(for: keyCode)
    }
}

/// The canonical hotkey set and the merge logic shared by the daemon
/// (dispatch + reload), the Settings UI (editing), and the test suite.
public enum HotkeyBindings {
    /// Every action that can be bound to a key in main mode, and sent with
    /// `tessera send`.
    public static let canonicalActions: [String] = [
        "tile", "focusLeft", "focusRight", "focusUp", "focusDown",
        "cycleNext", "cyclePrev", "remove", "fullscreen",
        "toggleSplit", "resizeShrink", "resizeGrow", "cycleLayout",
        "swapLeft", "swapRight", "swapUp", "swapDown",
        "toggleFloat", "balance", "moveToNextDisplay",
        "resizeNarrower", "resizeWider", "resizeShorter", "resizeTaller",
        "previousWorkspace",
    ] + VirtualWorkspaces.numbers.map { "workspace\($0)" }
      + VirtualWorkspaces.numbers.map { "moveToWorkspace\($0)" }
      + ["enterResizeMode", "enterServiceMode", "quit"]

    /// Actions that keep firing while their key is held down. The others run
    /// once per press: a held toggle would flicker back and forth.
    public static func repeatsWhileHeld(_ action: String) -> Bool {
        ["focus", "swap", "resize", "cycleNext", "cyclePrev"].contains { action.hasPrefix($0) }
    }

    /// Built-in main-mode bindings of the Tessera preset. Modifier aliases in `normalizedFlags` are already
    /// resolved to canonical (`"opt"`, not `"alt"`; `"cmd"`, not `"command"`).
    public static let defaults: [HotkeyBinding] = [
        HotkeyBinding(action: "tile", keyCode: 36, flags: ["cmd", "opt"]),        // Return
        HotkeyBinding(action: "quit", keyCode: 12, flags: ["cmd", "opt", "shift"]), // Q
        HotkeyBinding(action: "focusLeft", keyCode: 4, flags: ["cmd", "opt"]),    // H
        HotkeyBinding(action: "focusLeft", keyCode: 40, flags: ["cmd", "opt"]),   // K — vim previous, aliased to focus left
        HotkeyBinding(action: "focusRight", keyCode: 37, flags: ["cmd", "opt"]),  // L
        HotkeyBinding(action: "focusRight", keyCode: 38, flags: ["cmd", "opt"]),  // J — vim next, aliased to focus right
        HotkeyBinding(action: "focusUp", keyCode: 34, flags: ["cmd", "opt"]),     // I
        HotkeyBinding(action: "focusDown", keyCode: 46, flags: ["cmd", "opt"]),   // M
        HotkeyBinding(action: "remove", keyCode: 13, flags: ["cmd", "opt"]),      // W
        HotkeyBinding(action: "cycleNext", keyCode: 125, flags: ["cmd", "opt"]),  // Down arrow
        HotkeyBinding(action: "cyclePrev", keyCode: 126, flags: ["cmd", "opt"]),  // Up arrow
        HotkeyBinding(action: "fullscreen", keyCode: 3, flags: ["cmd", "opt"]),   // F
        HotkeyBinding(action: "resizeShrink", keyCode: 33, flags: ["cmd", "opt"]), // [
        HotkeyBinding(action: "resizeGrow", keyCode: 30, flags: ["cmd", "opt"]),  // ]
        HotkeyBinding(action: "cycleLayout", keyCode: 47, flags: ["cmd", "opt"]), // Period
        HotkeyBinding(action: "toggleSplit", keyCode: 49, flags: ["cmd", "opt"]), // Space
        // Rearranging: the focus keys plus Shift.
        HotkeyBinding(action: "swapLeft", keyCode: 4, flags: ["cmd", "opt", "shift"]),   // H
        HotkeyBinding(action: "swapRight", keyCode: 37, flags: ["cmd", "opt", "shift"]), // L
        HotkeyBinding(action: "swapUp", keyCode: 34, flags: ["cmd", "opt", "shift"]),    // I
        HotkeyBinding(action: "swapDown", keyCode: 46, flags: ["cmd", "opt", "shift"]),  // M
        HotkeyBinding(action: "toggleFloat", keyCode: 3, flags: ["cmd", "opt", "shift"]), // F
        HotkeyBinding(action: "balance", keyCode: 11, flags: ["cmd", "opt", "shift"]),   // B
        HotkeyBinding(action: "moveToNextDisplay", keyCode: 45, flags: ["cmd", "opt", "shift"]), // N
        HotkeyBinding(action: "previousWorkspace", keyCode: 48, flags: ["cmd", "opt"]),  // Tab
        HotkeyBinding(action: "enterResizeMode", keyCode: 15, flags: ["cmd", "opt"]),    // R
        HotkeyBinding(action: "enterServiceMode", keyCode: 41, flags: ["cmd", "opt"]),   // Semicolon
    ] + HotkeyPreset.workspaceBindings(modifiers: "cmd-alt")

    /// The current action->default combo map (single binding per action;
    /// arbitrary for actions with aliases but stable ordering by keyCode).
    public static func defaultDisplay(for action: String) -> String? {
        defaults.filter { $0.action == action }
            .sorted { $0.keyCode < $1.keyCode }
            .first?
            .display
    }

    /// All bindings in effect: the preset with the config's overrides applied.
    /// `modes` holds the overrides for modes other than main.
    public static func resolve(preset: HotkeyPreset,
                               hotkeys: [String: HotkeyOverride]? = nil,
                               modes: [HotkeyMode: [String: HotkeyOverride]] = [:]) -> [HotkeyBinding] {
        HotkeyMode.allCases.flatMap { mode in
            merge(defaults: preset.bindings(in: mode),
                  overrides: mode == .main ? hotkeys : modes[mode],
                  mode: mode)
        }
    }

    /// Merge one mode's `overrides` onto its `defaults`.
    ///
    /// Each combo an override binds is freed from whoever else used it; the same
    /// key under other modifiers is a different hotkey and is left alone. An
    /// `.exact` override replaces the action's defaults, `.add` keeps them.
    /// Overrides are processed in action order so a combo shared by two
    /// overrides goes to the later one deterministically.
    public static func merge(defaults: [HotkeyBinding],
                             overrides: [String: HotkeyOverride]?,
                             mode: HotkeyMode = .main) -> [HotkeyBinding] {
        var result = defaults
        guard let overrides, !overrides.isEmpty else { return result }
        for (action, override) in overrides.sorted(by: { $0.key < $1.key }) {
            let specs = override.specs.filter { isUsable($0, in: mode) }
            // Every combo was unusable: a mistake, not a request to unbind.
            guard !specs.isEmpty || override.specs.isEmpty else { continue }
            if case .exact = override { result.removeAll { $0.action == action } }
            for spec in specs {
                let flags = normalizedFlags(spec.flags)
                result.removeAll { $0.keyCode == spec.keyCode && normalizedFlags($0.flags) == flags }
                result.append(HotkeyBinding(action: action, keyCode: spec.keyCode, flags: flags, mode: mode))
            }
        }
        return result
    }

    /// In main mode a combo without modifiers would match every press of the
    /// bare key and swallow it globally.
    public static func isUsable(_ spec: HotkeySpec, in mode: HotkeyMode) -> Bool {
        mode != .main || !normalizedFlags(spec.flags).isEmpty
    }

    /// Drop main-mode overrides that only repeat `preset`'s own keys. Older
    /// versions wrote such overrides into the example config; left in place they
    /// would carry those keys over when the user switches preset.
    public static func removingRedundant(_ overrides: [String: HotkeyOverride],
                                         of preset: HotkeyPreset) -> [String: HotkeyOverride] {
        let defaults = preset.bindings(in: .main)
        return overrides.filter { action, override in
            let own = Set(defaults.filter { $0.action == action }.map(\.display))
            let given = Set(override.specs.map(\.display))
            return switch override {
            case .add: !given.isSubset(of: own)
            case .exact: given != own
            }
        }
    }

    /// All active combos for an action (aliases included), sorted by key code.
    public static func activeCombos(_ bindings: [HotkeyBinding], action: String,
                                    mode: HotkeyMode = .main) -> [String] {
        bindings
            .filter { $0.action == action && $0.mode == mode }
            .sorted { $0.keyCode < $1.keyCode }
            .map(\.display)
    }

    private static let flagOrder: [String] = ["cmd", "opt", "shift", "ctrl", "fn", "caps"]

    /// Canonical flag-name order for storage: `["cmd","opt","shift","ctrl","fn","caps"]`.
    public static func normalizedFlags(_ flags: [String]) -> [String] {
        var set: Set<String> = []
        for flag in flags {
            switch flag.lowercased() {
            case "cmd", "command": set.insert("cmd")
            case "opt", "alt", "option": set.insert("opt")
            case "shift": set.insert("shift")
            case "ctrl", "control": set.insert("ctrl")
            case "fn": set.insert("fn")
            case "caps", "capslock": set.insert("caps")
            default: continue
            }
        }
        return flagOrder.filter { set.contains($0) }
    }
}

extension HotkeyBindings {
    /// Symbols for a set of flag names, in display order (command, option,
    /// shift, control, fn, caps — matches the README's ⌘⌥[).
    public static func symbols(for flags: [String]) -> String {
        let table: [String: String] = [
            "ctrl": "⌃", "opt": "⌥", "shift": "⇧",
            "cmd": "⌘", "fn": "fn", "caps": "⇪",
        ]
        let order = ["cmd", "opt", "shift", "ctrl", "fn", "caps"]
        var used: Set<String> = []
        var out = ""
        for name in order {
            guard flags.contains(name), !used.contains(name) else { continue }
            used.insert(name)
            out += table[name] ?? ""
        }
        return out
    }

    /// Glyph for a US-layout virtual key code; falls back to "Key 0xNN".
    public static func keySymbol(for keyCode: UInt16) -> String {
        // US ANSI layout.
        let letters: [UInt16: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L",
            38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 50: "`",
        ]
        let extras: [UInt16: String] = [
            36: "⏎", 48: "⇥", 49: "Space", 51: "⌫", 53: "Esc", 122: "F1",
            120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
            100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
            115: "↖", 116: "⇞", 117: "⌦", 119: "↘", 121: "⇟", 123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        if let symbol = letters[keyCode] ?? extras[keyCode] {
            return symbol
        }
        return String(format: "Key 0x%02X", keyCode)
    }
}