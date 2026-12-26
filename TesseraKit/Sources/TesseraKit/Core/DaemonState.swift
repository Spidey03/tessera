import Foundation

/// What the menu bar shows about the running daemon, as sent between the two
/// processes.
public struct DaemonState: Equatable, Sendable {
    public static let notificationName = "TesseraDaemonStateDidChange"

    public var mode: HotkeyMode
    /// Workspace on the active display; nil while workspaces are not in use.
    public var workspace: Int?

    public init(mode: HotkeyMode = .main, workspace: Int? = nil) {
        self.mode = mode
        self.workspace = workspace
    }

    public init(userInfo: [AnyHashable: Any]?) {
        mode = (userInfo?["mode"] as? String).flatMap(HotkeyMode.init) ?? .main
        workspace = userInfo?["workspace"] as? Int
    }

    public var userInfo: [AnyHashable: Any] {
        var info: [AnyHashable: Any] = ["mode": mode.rawValue]
        info["workspace"] = workspace
        return info
    }

    /// Text beside the menu bar icon, e.g. `"2"` or `"2 RESIZE"`.
    public var label: String {
        [workspace.map(String.init), mode == .main ? nil : mode.rawValue.uppercased()]
            .compactMap(\.self).joined(separator: " ")
    }
}

/// Recording a hotkey in Settings.
public enum HotkeyRecording {
    /// Seconds after which recording ends and paused hotkeys work again.
    public static let timeout: TimeInterval = 10
}
