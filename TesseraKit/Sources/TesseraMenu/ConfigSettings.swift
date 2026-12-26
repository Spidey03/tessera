import AppKit
import Foundation
import TesseraKit

/// In-memory editing session for `~/.config/tessera/config.json`.
///
/// Loads the file (or `TesseraConfig()` defaults if absent), edits the
/// keys this UI knows about, and writes the file back while preserving
/// every key the UI does not edit (`excludedSubroles`, `multiMonitor`,
/// `floatingApps`, ...).
final class ConfigSettings {
    private let configURL: URL
    private var dict: [String: Any] = [:]
    private let defaults = TesseraConfig()

    /// One row in the per-app rules editor. `bundleID` empty = row ignored on save.
    struct AppRule {
        var bundleID: String
        var rule: AppTilingRule

        init(bundleID: String, rule: AppTilingRule) {
            self.bundleID = bundleID
            self.rule = rule
        }
    }

    init(configURL: URL) {
        self.configURL = configURL
        reload()
    }

    /// Drop unsaved edits and read the file again.
    func reload() {
        if let data = try? Data(contentsOf: configURL),
           let object = try? JSONSerialization.jsonObject(with: data),
           let root = object as? [String: Any] {
            dict = root
        } else {
            dict = [:]
        }
    }

    private func number(_ key: String) -> NSNumber? {
        dict[key] as? NSNumber
    }

    var gapSize: Double {
        get { number("gapSize")?.doubleValue ?? defaults.gapSize }
        set { dict["gapSize"] = newValue }
    }

    var outerGap: Double {
        get { number("outerGap")?.doubleValue ?? defaults.outerGap }
        set { dict["outerGap"] = newValue }
    }

    var newWindowFocus: Bool {
        get { dict["newWindowFocus"] as? Bool ?? defaults.newWindowFocus }
        set { dict["newWindowFocus"] = newValue }
    }

    var animationEnabled: Bool {
        get { dict["animationEnabled"] as? Bool ?? defaults.animationEnabled }
        set { dict["animationEnabled"] = newValue }
    }

    var animationSteps: Int {
        get { number("animationSteps")?.intValue ?? defaults.animationSteps }
        set { dict["animationSteps"] = max(1, min(60, newValue)) }
    }

    var animationDuration: Double {
        get { number("animationDuration")?.doubleValue ?? defaults.animationDuration }
        set { dict["animationDuration"] = newValue }
    }

    var animationCurve: AnimationCurve {
        get {
            guard let raw = dict["animationCurve"] as? String else { return defaults.animationCurve }
            return AnimationCurve(configValue: raw)
        }
        set { dict["animationCurve"] = newValue.rawValue }
    }

    /// Per-window stagger in seconds. Clamped to 0…0.05 s: at 0.05 a 10-window
    /// tile takes half a second longer to settle, which is the point where a
    /// stagger stops reading as polish and starts reading as lag.
    var animationStagger: Double {
        get { number("animationStagger")?.doubleValue ?? defaults.animationStagger }
        set { dict["animationStagger"] = max(0, min(0.05, newValue)) }
    }

    /// App rules as a sorted list (keys `appRules` in config JSON map to `"normal"`,
    /// `"ignore"`, `"float"`, `"sticky"`).
    var appRules: [String: AppTilingRule] {
        get {
            guard let raw = dict["appRules"] as? [String: String] else {
                return defaults.appRules
            }
            var result: [String: AppTilingRule] = [:]
            for (bundleID, value) in raw {
                if let rule = AppTilingRule(rawValue: value) {
                    result[bundleID] = rule
                }
            }
            return result
        }
        set {
            var raw: [String: String] = [:]
            for (bundleID, rule) in newValue where !bundleID.isEmpty {
                raw[bundleID] = rule.rawValue
            }
            dict["appRules"] = raw
        }
    }

    /// Default hotkeys that the overrides apply on top of.
    var hotkeyPreset: HotkeyPreset {
        get { (dict["hotkeyPreset"] as? String).flatMap(HotkeyPreset.init) ?? .tessera }
        set {
            let old = hotkeyPreset
            guard newValue != old else { return }
            // Real customizations carry over; copies of the old defaults do not.
            let kept = HotkeyBindings.removingRedundant(hotkeyOverrides(in: .main), of: old)
            for action in hotkeyOverrides(in: .main).keys where kept[action] == nil {
                setHotkeyOverride(nil, for: action, in: .main)
            }
            dict["hotkeyPreset"] = newValue.rawValue
        }
    }

    /// The bindings the daemon will use with these settings.
    var hotkeyBindings: [HotkeyBinding] {
        HotkeyBindings.resolve(preset: hotkeyPreset, hotkeys: hotkeyOverrides(in: .main), modes: [
            .resize: hotkeyOverrides(in: .resize), .service: hotkeyOverrides(in: .service),
        ])
    }

    /// Overrides by action. Malformed entries are skipped, but stay in the file.
    func hotkeyOverrides(in mode: HotkeyMode) -> [String: HotkeyOverride] {
        rawOverrides(in: mode).compactMapValues { entry in
            guard let data = try? JSONSerialization.data(withJSONObject: entry, options: .fragmentsAllowed) else { return nil }
            return try? JSONDecoder().decode(HotkeyOverride.self, from: data)
        }
    }

    /// Nil goes back to the preset's keys.
    func setHotkeyOverride(_ override: HotkeyOverride?, for action: String, in mode: HotkeyMode) {
        var raw = rawOverrides(in: mode)
        raw[action] = override.flatMap { override in
            (try? JSONEncoder().encode(override)).flatMap {
                try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed)
            }
        }
        if mode == .main {
            dict["hotkeys"] = raw.isEmpty ? nil : raw
        } else {
            var modes = dict["modes"] as? [String: Any] ?? [:]
            modes[mode.rawValue] = raw.isEmpty ? nil : raw
            dict["modes"] = modes.isEmpty ? nil : modes
        }
    }

    private func rawOverrides(in mode: HotkeyMode) -> [String: Any] {
        let raw = mode == .main ? dict["hotkeys"] : (dict["modes"] as? [String: Any])?[mode.rawValue]
        return raw as? [String: Any] ?? [:]
    }

    @discardableResult
    func save() -> Bool {
        do {
            let fm = FileManager.default
            let dir = configURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .withoutEscapingSlashes])
            try data.write(to: configURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}