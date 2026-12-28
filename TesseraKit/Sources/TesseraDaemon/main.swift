import Foundation
import TesseraKit

/// Release version. Must match the root `VERSION` file; `scripts/check_version.sh`
/// fails CI if it drifts. Swift cannot read VERSION at compile time, so this is a checked copy.
let version = "0.4.1"

setbuf(stdout, nil)
setbuf(stderr, nil)

if CommandLine.arguments.contains("--version") {
    print(version)
    exit(0)
}

if CommandLine.arguments.contains("--help") {
    print("""
    Usage: TesseraDaemon [options]
           TesseraDaemon send <action>

    BSP tiling window manager for macOS.

    Options:
      --version   Print the version and exit.
      --help      Show this help and exit.

    send <action>   Tell the running daemon to do something, e.g. from a script:
      \(DaemonCommand.names.joined(separator: "\n  "))

    Hotkeys (default, configurable via ~/.config/tessera/config.json):
    \(HotkeyBindings.canonicalActions.compactMap { action in
          let combos = HotkeyBindings.activeCombos(HotkeyBindings.defaults, action: action)
          return combos.isEmpty ? nil : "  " + combos.joined(separator: " / ") + "  " + action
      }.joined(separator: "\n"))

    In resize mode (stays until Esc):
    \(HotkeyPreset.tessera.bindings(in: .resize).map { "  \($0.display)  \($0.action)" }.joined(separator: "\n"))

    In service mode (one command, then back):
    \(HotkeyPreset.tessera.bindings(in: .service).map { "  \($0.display)  \($0.action)" }.joined(separator: "\n"))

    Layout modes, window order and split sizes persist across restarts in
    ~/.config/tessera/state.json.
    """)
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "send" {
    exit(DaemonCommand.send(Array(CommandLine.arguments.dropFirst(2))))
}

if let unknown = CommandLine.arguments.dropFirst().first {
    // Without this, a mistyped command would start a second daemon.
    fputs("Unknown argument '\(unknown)'. See --help.\n", stderr)
    exit(2)
}

DaemonLog.secure()

print("""
╔══════════════════════════════════════════╗
║         Tessera — Tiling Daemon          ║
╚══════════════════════════════════════════╝
""")

ConfigLoader.ensureConfigDir()
let loaded = ConfigLoader.load()
let layoutState = LayoutStateStore.load(from: ConfigLoader.statePath)
if !layoutState.displayModes.isEmpty {
    print("[state] restored \(layoutState.displayModes.count) per-display layout override(s) from \(ConfigLoader.statePath.path)")
}
let tiler = Tiler(config: loaded.tesseraConfig, layoutState: layoutState)
let daemon = Daemon(tiler: tiler, hotkeys: loaded.hotkeys)
daemon.run()
