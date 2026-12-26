import Foundation
import TesseraKit

/// `tessera send <action>`: drive the running daemon from a shell or script,
/// over the same channel the menu bar app uses.
enum DaemonCommand {
    static let names: [String] = HotkeyBindings.canonicalActions + ["exitMode", "reload"]
        + LayoutMode.allCases.map { "setLayout:\($0.rawValue)" }

    /// Returns the process exit code.
    static func send(_ arguments: [String]) -> Int32 {
        guard arguments.count == 1, let action = arguments.first, names.contains(action) else {
            fputs("Usage: send <action>, where <action> is one of:\n  \(names.joined(separator: "\n  "))\n", stderr)
            return 2
        }
        let pidFile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Tessera/daemon.pid")
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0 else {
            fputs("The Tessera daemon is not running.\n", stderr)
            return 1
        }
        DistributedNotificationCenter.default().postNotificationName(
            .tesseraCommand, object: nil, userInfo: ["action": action], deliverImmediately: true)
        return 0
    }
}
