#if os(macOS)
import Foundation

/// Runs a shell command with administrator privileges via the system
/// password prompt. Callers must single-quote every interpolated path with
/// `quote(_:)` — never interpolate raw strings.
enum AdminShell {
    /// POSIX single-quoting: safe against spaces, quotes, and shell
    /// metacharacters in file names.
    static func quote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Returns the full result so callers can show the real failure reason
    /// instead of a generic "failed".
    @discardableResult
    static func run(_ command: String) -> Shell.Result {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        // No timeout: this blocks on the user typing a password.
        var result = Shell.run("/usr/bin/osascript", ["-e", script], timeout: nil)

        // osascript reports a user-cancelled prompt as error -128.
        if !result.ok, result.stderr.contains("-128") {
            result = Shell.Result(
                status: result.status, stdout: result.stdout,
                stderr: "Cancelled — administrator password not entered."
            )
        }
        return result
    }
}
#endif
