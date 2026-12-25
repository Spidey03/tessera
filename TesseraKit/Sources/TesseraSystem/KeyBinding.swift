import CoreGraphics

/// A resolved hotkey in the form the event tap compares against.
public struct KeyBinding: Sendable {
    public let keyCode: CGKeyCode
    public let flags: CGEventFlags
    public let action: String

    public init(keyCode: CGKeyCode, flags: CGEventFlags, action: String) {
        self.keyCode = keyCode
        self.flags = flags
        self.action = action
    }

    /// Modifiers that distinguish one hotkey from another.
    private static let exactModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskShift, .maskControl]

    /// ⌘⌥⇧⌃ must match exactly, so ⌘⌥H and ⌘⌥⇧H can be different hotkeys.
    /// Anything else the event carries (caps lock, the fn/numeric-pad flags of
    /// arrow keys, device bits) is ignored unless the binding asks for it.
    public func matches(event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.keyboardEventKeycode) == keyCode else { return false }
        // A binding with no modifiers must never match: it would swallow the
        // bare key globally.
        guard !flags.isEmpty else { return false }
        return flags.isSubset(of: event.flags)
            && flags.intersection(Self.exactModifiers) == event.flags.intersection(Self.exactModifiers)
    }
}
