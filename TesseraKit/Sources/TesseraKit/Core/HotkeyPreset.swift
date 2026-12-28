/// A set of bindings that is active at one time. Outside `main`, keys work
/// without modifiers.
public enum HotkeyMode: String, Codable, CaseIterable, Sendable {
    /// Always active unless another mode has been entered.
    case main
    /// Stays active until left, so sizes can be adjusted step by step.
    case resize
    /// Rarely used commands on plain keys. Left after one command.
    case service

    /// The mode an action switches to; nil for an ordinary action.
    public static func target(of action: String) -> HotkeyMode? {
        switch action {
        case "enterResizeMode": .resize
        case "enterServiceMode": .service
        case "exitMode": .main
        default: nil
        }
    }
}

/// A built-in set of default hotkeys (config `"hotkeyPreset"`). Overrides under
/// `"hotkeys"` and `"modes"` apply on top.
public enum HotkeyPreset: String, Codable, CaseIterable, Sendable {
    case tessera
    case aerospace

    public var displayName: String {
        switch self {
        case .tessera: "Tessera (⌘⌥)"
        case .aerospace: "AeroSpace (⌥)"
        }
    }

    /// Default bindings, all modes.
    public var bindings: [HotkeyBinding] {
        let main = self == .tessera ? HotkeyBindings.defaults : Self.aerospaceMain
        return main + Self.modeBindings
    }

    public func bindings(in mode: HotkeyMode) -> [HotkeyBinding] {
        bindings.filter { $0.mode == mode }
    }

    /// AeroSpace's default config where it has an equivalent command. The rest
    /// use free ⌥ combos, or are left to service mode.
    private static let aerospaceMain: [HotkeyBinding] = bind(.main, [
        ("focusLeft", "alt-h"), ("focusDown", "alt-j"), ("focusUp", "alt-k"), ("focusRight", "alt-l"),
        ("swapLeft", "alt-shift-h"), ("swapDown", "alt-shift-j"),
        ("swapUp", "alt-shift-k"), ("swapRight", "alt-shift-l"),
        ("resizeShrink", "alt-minus"), ("resizeGrow", "alt-equal"),
        ("toggleSplit", "alt-slash"), ("cycleLayout", "alt-comma"),
        ("previousWorkspace", "alt-tab"),
        ("fullscreen", "alt-shift-f"), ("toggleFloat", "alt-shift-space"),
        ("moveToNextDisplay", "alt-shift-n"), ("tile", "alt-shift-enter"),
        ("enterResizeMode", "alt-r"), ("enterServiceMode", "alt-shift-semicolon"),
    ]) + workspaceBindings(modifiers: "alt")

    private static let modeBindings: [HotkeyBinding] = bind(.resize, [
        ("resizeNarrower", "h"), ("resizeTaller", "j"), ("resizeShorter", "k"), ("resizeWider", "l"),
        ("balance", "b"), ("exitMode", "enter"), ("exitMode", "esc"),
    ]) + bind(.service, [
        ("tile", "t"), ("balance", "r"), ("toggleFloat", "f"), ("toggleSplit", "s"),
        ("cycleLayout", "l"), ("moveToNextDisplay", "n"), ("reload", "c"), ("quit", "q"),
        ("exitMode", "enter"), ("exitMode", "esc"),
    ])

    static func bind(_ mode: HotkeyMode, _ combos: [(action: String, combo: String)]) -> [HotkeyBinding] {
        combos.map { action, combo in
            guard let spec = HotkeySpec(combo) else { preconditionFailure("bad built-in combo \(combo)") }
            return HotkeyBinding(action: action, keyCode: spec.keyCode, flags: spec.flags, mode: mode)
        }
    }

    /// `modifiers`-1…9 switches workspace; with Shift it sends the window there.
    static func workspaceBindings(modifiers: String) -> [HotkeyBinding] {
        bind(.main, VirtualWorkspaces.numbers.flatMap {
            [("workspace\($0)", "\(modifiers)-\($0)"), ("moveToWorkspace\($0)", "\(modifiers)-shift-\($0)")]
        })
    }
}
