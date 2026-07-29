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

        // Wait on a semaphore the termination handler signals, rather than
        // polling: a long timeout (disk verification allows 15 minutes) would
        // otherwise spin a thread from the cooperative pool for the duration.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        if let timeout {
            if exited.wait(timeout: .now() + timeout) == .timedOut {
                process.terminate()
                // Give it a moment to die and the readers to finish, then
                // report whatever was captured before the cutoff.
                _ = exited.wait(timeout: .now() + 3)
                _ = group.wait(timeout: .now() + 3)
                lock.lock()
                let partial = String(data: errData, encoding: .utf8) ?? ""
                let partialOut = String(data: outData, encoding: .utf8) ?? ""
                lock.unlock()
                return Result(
                    status: -2,
                    stdout: partialOut,
                    stderr: partial.isEmpty
                        ? "Timed out after \(Int(timeout)) seconds."
                        : "Timed out after \(Int(timeout)) seconds. \(partial)"
                )
            }
        } else {
            exited.wait()
        }

        process.waitUntilExit()
        _ = group.wait(timeout: .now() + 10)
        lock.lock()
        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        lock.unlock()
        return Result(status: process.terminationStatus, stdout: out, stderr: err)
    }

    /// Runs a shell command line through `/bin/sh -c`.
    static func sh(_ command: String, timeout: TimeInterval? = 120) -> Result {
        run("/bin/sh", ["-c", command], timeout: timeout)
    }
}
#endif
