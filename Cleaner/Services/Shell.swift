#if os(macOS)
import Foundation

/// Runs command-line tools safely.
///
/// The critical detail: stdout and stderr are drained **concurrently** while
/// the child runs. A `Pipe` has a ~64 KB kernel buffer, so a process that
/// writes more than that blocks forever if nobody is reading — and
/// `waitUntilExit()` then never returns. (`lsregister -dump` alone emits
/// ~25 MB.) Every tool invocation in the app goes through here.
enum Shell {
    struct Result {
        let status: Int32
        let stdout: String
        let stderr: String

        var ok: Bool { status == 0 }

        /// Best-effort human-readable failure reason.
        var failureMessage: String {
            let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !err.isEmpty { return err.components(separatedBy: "\n").prefix(3).joined(separator: " ") }
            let out = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !out.isEmpty { return out.components(separatedBy: "\n").prefix(3).joined(separator: " ") }
            switch status {
            case -1: return "Couldn't start the command."
            case -2: return "Timed out."
            default: return "Exited with code \(status)."
            }
        }
    }

    /// Runs `tool` with `arguments`. `timeout` guards against a tool that
    /// never returns; nil means wait indefinitely (use only for
    /// user-authorized prompts, which block on human input).
    static func run(
        _ tool: String,
        _ arguments: [String] = [],
        timeout: TimeInterval? = 120
    ) -> Result {
        guard FileManager.default.isExecutableFile(atPath: tool) else {
            return Result(status: -1, stdout: "", stderr: "\(tool) is not available on this version of macOS.")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        // Never inherit stdin: a tool that prompts would block forever.
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return Result(status: -1, stdout: "", stderr: error.localizedDescription)
        }

        let group = DispatchGroup()
        let lock = NSLock()
        var outData = Data(), errData = Data()
        for (pipe, isStdout) in [(outPipe, true), (errPipe, false)] {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                lock.lock()
                if isStdout { outData = data } else { errData = data }
                lock.unlock()
                group.leave()
            }
        }

        if let timeout {
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline {
                usleep(50_000)
            }
            if process.isRunning {
                process.terminate()
                // Give it a moment to die, then stop waiting on the readers.
                _ = group.wait(timeout: .now() + 3)
                return Result(
                    status: -2, stdout: "",
                    stderr: "Timed out after \(Int(timeout)) seconds."
                )
            }
        }

        process.waitUntilExit()
        _ = group.wait(timeout: .now() + 10)
        return Result(
            status: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }

    /// Runs a shell command line through `/bin/sh -c`.
    static func sh(_ command: String, timeout: TimeInterval? = 120) -> Result {
        run("/bin/sh", ["-c", command], timeout: timeout)
    }
}
#endif
