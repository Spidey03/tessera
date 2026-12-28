import AppKit

/// Holds the keyboard while a workspace is empty, so typing does not reach a
/// window nobody can see. An invisible panel takes key focus without activating
/// an app: activating one makes macOS switch to a Space where it has windows.
@MainActor
final class KeyboardSink {
    /// Called when something else takes the keyboard.
    var onRelease: (() -> Void)?

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        // Without this, every key press beeps.
        override func keyDown(with event: NSEvent) {}
    }

    private let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private var observer: NSObjectProtocol?

    init() {
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                          object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onRelease?() }
        }
    }

    var isHolding: Bool { panel.isKeyWindow }

    func hold() { panel.makeKeyAndOrderFront(nil) }

    func release() { panel.orderOut(nil) }
}
