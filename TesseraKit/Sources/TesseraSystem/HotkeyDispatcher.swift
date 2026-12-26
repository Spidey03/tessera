import CoreGraphics
import Foundation
import TesseraKit

/// Decides what a key press means, given the bindings and the active mode.
public struct HotkeyDispatcher: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Not ours: the app in front gets the key.
        case pass
        /// Handled here (mode switch, or repeat of a held key).
        case consumed
        case action(String)
    }

    public var bindings: [KeyBinding]
    public var mode: HotkeyMode = .main
    /// Until then every key passes, so Settings can record a combo that is
    /// already bound. A time rather than a flag: hotkeys come back by
    /// themselves if the menu app dies while recording.
    public var pausedUntil: Date = .distantPast

    /// The mode the last fresh key press was handled in.
    private var pressMode: HotkeyMode = .main

    private static let escape: Int64 = 53

    public init(bindings: [KeyBinding]) {
        self.bindings = bindings
    }

    public mutating func handle(_ event: CGEvent, now: Date = Date()) -> Outcome {
        guard now >= pausedUntil else { return .pass }
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        // The press switched mode and the key is still held. Its repeats belong
        // to neither the new mode nor the app in front.
        if isRepeat, pressMode != mode { return .consumed }
        pressMode = mode

        if let binding = bindings.first(where: { $0.mode == mode && $0.matches(event: event) }) {
            if isRepeat, !HotkeyBindings.repeatsWhileHeld(binding.action) { return .consumed }
            if let target = HotkeyMode.target(of: binding.action) {
                mode = target
                return .consumed
            }
            if mode == .service { mode = .main }
            return .action(binding.action)
        }

        guard mode != .main else { return .pass }
        // Always a way out: Esc, even if the user bound exitMode elsewhere, and
        // the combo that entered this mode.
        let current = mode
        let entered = bindings.contains {
            $0.mode == .main && HotkeyMode.target(of: $0.action) == current && $0.matches(event: event)
        }
        guard entered || event.getIntegerValueField(.keyboardEventKeycode) == Self.escape else { return .pass }
        mode = .main
        return .consumed
    }
}
