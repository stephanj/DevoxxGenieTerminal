import Foundation

enum ShellEvent {
    case output(String)
    case finished(exitCode: Int32)
}

class Shell {
    private func expandTilde(_ command: String) -> String {
        if let home = ProcessInfo.processInfo.environment["HOME"] {
            return command.replacingOccurrences(of: "~/", with: "\(home)/")
        }
        return command
    }

    /// Runs a command and streams its combined stdout/stderr as it is
    /// produced, ending with a `.finished` event carrying the exit code.
    /// Cancelling the consuming task terminates the underlying process.
    func stream(_ command: String, currentDirectory: URL) -> AsyncThrowingStream<ShellEvent, Error> {
        let expandedCommand = expandTilde(command)
        let process = Process()
        let pipe = Pipe()

        // Configure process
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-l", "-c", expandedCommand]
        process.standardOutput = pipe
        process.standardError = pipe

        process.currentDirectoryURL = currentDirectory

        // Setup environment including HOME
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let home = ProcessInfo.processInfo.environment["HOME"] {
            environment["HOME"] = home
        }
        process.environment = environment

        return AsyncThrowingStream { continuation in
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    process.waitUntilExit()
                    continuation.yield(.finished(exitCode: process.terminationStatus))
                    continuation.finish()
                } else if let text = String(data: data, encoding: .utf8) {
                    continuation.yield(.output(text))
                }
            }

            continuation.onTermination = { termination in
                if case .cancelled = termination, process.isRunning {
                    process.terminate()
                }
            }

            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.finish(throwing: ShellError.executionFailed(error))
            }
        }
    }
}

enum ShellError: LocalizedError {
    case commandFailed(command: String, status: Int32, output: String)
    case executionFailed(Error)

    var errorDescription: String? {
        switch self {
        case .commandFailed(let command, let status, let output):
            return "Command '\(command)' failed with status \(status): \(output)"
        case .executionFailed(let error):
            return "Failed to execute command: \(error.localizedDescription)"
        }
    }
}
