/// Titles and grouping of the actions in Settings → Shortcuts.
public enum HotkeyCatalog {
    public struct Section: Sendable {
        public let title: String
        public let mode: HotkeyMode
        public let actions: [String]
    }

    public static let sections: [Section] = [
        Section(title: "Focus", mode: .main,
                actions: ["focusLeft", "focusRight", "focusUp", "focusDown", "cycleNext", "cyclePrev"]),
        Section(title: "Move", mode: .main,
                actions: ["swapLeft", "swapRight", "swapUp", "swapDown", "moveToNextDisplay"]),
        Section(title: "Workspaces", mode: .main,
                actions: ["previousWorkspace"] + VirtualWorkspaces.numbers.map { "workspace\($0)" }
                    + VirtualWorkspaces.numbers.map { "moveToWorkspace\($0)" }),
        Section(title: "Layout", mode: .main,
                actions: ["tile", "balance", "toggleSplit", "cycleLayout", "resizeShrink", "resizeGrow",
                          "resizeNarrower", "resizeWider", "resizeShorter", "resizeTaller"]),
        Section(title: "Window", mode: .main, actions: ["toggleFloat", "remove", "fullscreen"]),
        Section(title: "Modes and daemon", mode: .main,
                actions: ["enterResizeMode", "enterServiceMode", "quit"]),
        Section(title: "In resize mode (stays on until you exit)", mode: .resize,
                actions: ["resizeNarrower", "resizeWider", "resizeShorter", "resizeTaller", "balance", "exitMode"]),
        Section(title: "In service mode (exits after one command)", mode: .service,
                actions: ["tile", "balance", "toggleFloat", "toggleSplit", "cycleLayout",
                          "moveToNextDisplay", "reload", "quit", "exitMode"]),
    ]

    private static let titles: [String: String] = [
        "tile": "Tile all windows",
        "focusLeft": "Focus left",
        "focusRight": "Focus right",
        "focusUp": "Focus up",
        "focusDown": "Focus down",
        "cycleNext": "Focus next window",
        "cyclePrev": "Focus previous window",
        "remove": "Take window out of the layout",
        "fullscreen": "Toggle fullscreen",
        "toggleSplit": "Toggle split direction",
        "resizeShrink": "Shrink split",
        "resizeGrow": "Grow split",
        "resizeNarrower": "Make window narrower",
        "resizeWider": "Make window wider",
        "resizeShorter": "Make window shorter",
        "resizeTaller": "Make window taller",
        "cycleLayout": "Cycle layout",
        "swapLeft": "Swap window left",
        "swapRight": "Swap window right",
        "swapUp": "Swap window up",
        "swapDown": "Swap window down",
        "toggleFloat": "Float or tile window",
        "balance": "Balance window sizes",
        "moveToNextDisplay": "Move window to next display",
        "previousWorkspace": "Back to previous workspace",
        "enterResizeMode": "Enter resize mode",
        "enterServiceMode": "Enter service mode",
        "exitMode": "Exit mode",
        "reload": "Reload config",
        "quit": "Quit daemon",
    ]

    public static func title(of action: String) -> String {
        if let title = titles[action] { return title }
        if let number = VirtualWorkspaces.number(in: action, prefix: "workspace") {
            return "Go to workspace \(number)"
        }
        if let number = VirtualWorkspaces.number(in: action, prefix: "moveToWorkspace") {
            return "Move window to workspace \(number)"
        }
        return action
    }
}
