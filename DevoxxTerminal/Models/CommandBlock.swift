import Foundation

/// A Warp-style block: a single command grouped with its (live streaming)
/// output, execution state and any insight produced by the local model.
@MainActor
final class CommandBlock: ObservableObject, Identifiable {
    enum Kind {
        /// Executed by the shell.
        case shell
        /// Conversational answer from the local model.
        case ai
    }

    enum Status: Equatable {
        case running
        case succeeded
        case failed(exitCode: Int32)
        case cancelled

        var isRunning: Bool { self == .running }
    }

    let id = UUID()
    let kind: Kind
    let command: String
    let workingDirectory: String
    let startedAt = Date()

    @Published private(set) var status: Status = .running
    @Published private(set) var outputText: String = ""
    @Published private(set) var exitCode: Int32?
    @Published private(set) var finishedAt: Date?

    /// Result of introspection by the local model (live or post-mortem).
    @Published var insight: String?
    @Published var isIntrospecting = false

    init(kind: Kind, command: String, workingDirectory: String) {
        self.kind = kind
        self.command = command
        self.workingDirectory = workingDirectory
    }

    func appendOutput(_ chunk: String) {
        outputText += chunk
    }

    func finish(exitCode: Int32) {
        guard status.isRunning else { return }
        self.exitCode = exitCode
        finishedAt = Date()
        status = exitCode == 0 ? .succeeded : .failed(exitCode: exitCode)
    }

    func markCancelled() {
        guard status.isRunning else { return }
        finishedAt = Date()
        status = .cancelled
    }

    var durationDescription: String? {
        guard let finishedAt else { return nil }
        let seconds = finishedAt.timeIntervalSince(startedAt)
        if seconds < 1 {
            return String(format: "%.0f ms", seconds * 1000)
        }
        return String(format: "%.1f s", seconds)
    }

    /// Serializes this block for the model context window. Output is
    /// tail-truncated so long outputs don't blow up the prompt for small
    /// local models — the tail is where errors usually are.
    func contextSnippet(maxOutputCharacters: Int) -> String {
        var lines = [kind == .ai ? "(ai) \(command)" : "$ \(command)"]

        let trimmedOutput = outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOutput.isEmpty {
            if trimmedOutput.count > maxOutputCharacters {
                lines.append("[output truncated]")
            }
            lines.append(String(trimmedOutput.suffix(maxOutputCharacters)))
        }

        switch status {
        case .running:
            lines.append("[still running]")
        case .succeeded:
            break
        case .failed(let exitCode):
            lines.append("[failed with exit code \(exitCode)]")
        case .cancelled:
            lines.append("[cancelled by user]")
        }

        return lines.joined(separator: "\n")
    }
}
