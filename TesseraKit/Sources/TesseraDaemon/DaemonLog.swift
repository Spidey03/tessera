import Foundation

/// Keeps the daemon's log file private and bounded. The log names apps and
/// window titles, so only the user should be able to read it.
enum DaemonLog {
    private static let maxBytes: off_t = 5_000_000

    /// Restrict the log to the user, and empty it when it is too large or was
    /// left readable by others. Versions up to 0.4.0 did the latter, and also
    /// logged every key press. Does nothing unless stdout is Tessera's own log.
    static func secure() {
        let logs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Tessera/daemon.log")
        var out = stat(), file = stat()
        guard fstat(STDOUT_FILENO, &out) == 0, stat(logs.path, &file) == 0,
              out.st_dev == file.st_dev, out.st_ino == file.st_ino else { return }
        if out.st_size > maxBytes || out.st_mode & 0o077 != 0 {
            ftruncate(STDOUT_FILENO, 0)
        }
        fchmod(STDOUT_FILENO, 0o600)
    }
}
