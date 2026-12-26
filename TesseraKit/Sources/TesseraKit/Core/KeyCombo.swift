/// Text form of a key combination in config.json, e.g. `"alt-shift-h"`. The key
/// names are the ones AeroSpace uses.
extension HotkeySpec {
    /// Every key that has a name, by US-layout virtual key code.
    private static let keyNames: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x",
        8: "c", 9: "v", 11: "b", 12: "q", 13: "w", 14: "e", 15: "r",
        16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "equal", 25: "9", 26: "7", 27: "minus", 28: "8", 29: "0",
        30: "rightSquareBracket", 31: "o", 32: "u", 33: "leftSquareBracket",
        34: "i", 35: "p", 37: "l", 38: "j", 39: "quote", 40: "k",
        41: "semicolon", 42: "backslash", 43: "comma", 44: "slash",
        45: "n", 46: "m", 47: "period", 50: "backtick",
        36: "enter", 48: "tab", 49: "space", 51: "backspace", 53: "esc",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6",
        98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12",
        115: "home", 116: "pageUp", 117: "forwardDelete", 119: "end", 121: "pageDown",
        123: "left", 124: "right", 125: "down", 126: "up",
    ]

    private static let keyAliases: [String: UInt16] = [
        "return": 36, "escape": 53, "=": 24, "[": 33, "]": 30, "'": 39,
        ";": 41, "\\": 42, ",": 43, "/": 44, ".": 47, "`": 50,
    ]

    private static let keyCodes: [String: UInt16] = keyNames.reduce(into: keyAliases) {
        $0[$1.value.lowercased()] = $1.key
    }

    /// Parse `"cmd-alt-h"`. Nil when a modifier or the key is unknown. A key
    /// without a name is written as its key code, e.g. `"alt-key110"`.
    public init?(_ text: String) {
        var parts = text.lowercased().split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard let key = parts.popLast() else { return nil }
        let flags = HotkeyBindings.normalizedFlags(parts)
        // normalizedFlags drops names it does not know, and repeats.
        guard flags.count == parts.count else { return nil }
        guard let keyCode = Self.keyCodes[key]
            ?? (key.hasPrefix("key") ? UInt16(key.dropFirst(3)) : nil) else { return nil }
        self.init(keyCode: keyCode, flags: flags)
    }

    /// The form `init?(_:)` reads back.
    public var configString: String {
        let modifiers = HotkeyBindings.normalizedFlags(flags).map { $0 == "opt" ? "alt" : $0 }
        return (modifiers + [Self.keyNames[keyCode] ?? "key\(keyCode)"]).joined(separator: "-")
    }

    /// The combination a key press stands for. Arrow and function keys always
    /// report fn, and Caps Lock may simply be on; neither is part of what the
    /// user pressed.
    public init(pressedKeyCode keyCode: UInt16, flags: [String]) {
        let reportsFn = keyCode >= 96
        self.init(keyCode: keyCode, flags: HotkeyBindings.normalizedFlags(flags).filter {
            $0 != "caps" && !(reportsFn && $0 == "fn")
        })
    }
}

/// What config.json says about one action's hotkeys.
public enum HotkeyOverride: Codable, Hashable, Sendable {
    /// `{"keyCode": 4, "flags": ["cmd"]}`, the original form: one more combo on
    /// top of the defaults.
    case add(HotkeySpec)
    /// `"alt-h"`, `["alt-h", "alt-left"]` or `[]`: exactly these combos.
    case exact([HotkeySpec])

    public func isUsable(in mode: HotkeyMode) -> Bool {
        specs.allSatisfy { HotkeyBindings.isUsable($0, in: mode) }
    }

    var specs: [HotkeySpec] {
        switch self {
        case let .add(spec): [spec]
        case let .exact(specs): specs
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        func parse(_ text: String) throws -> HotkeySpec {
            guard let spec = HotkeySpec(text) else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "\"\(text)\" is not a key combination (expected e.g. \"alt-shift-h\")")
            }
            return spec
        }
        if let text = try? container.decode(String.self) {
            self = .exact([try parse(text)])
        } else if let list = try? container.decode([String].self) {
            self = .exact(try list.map(parse))
        } else {
            self = .add(try container.decode(HotkeySpec.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .add(spec): try container.encode(spec)
        case let .exact(specs) where specs.count == 1: try container.encode(specs[0].configString)
        case let .exact(specs): try container.encode(specs.map(\.configString))
        }
    }
}
