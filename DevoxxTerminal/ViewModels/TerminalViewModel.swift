import Foundation

@MainActor
class TerminalViewModel: ObservableObject {
    @Published private(set) var blocks: [CommandBlock] = []
    @Published private(set) var currentDirectory: URL
    @Published var currentSuggestion: String?

    let ollamaService: OllamaService
    private let shell = Shell()
    private var runningTasks: [UUID: Task<Void, Never>] = [:]

    /// Context window limits keep prompts small enough for local models.
    private let maxContextBlocks = 6
    private let maxOutputCharactersPerBlock = 1_200
    /// A command still running after this delay gets introspected live.
    private let liveIntrospectionDelay: TimeInterval = 10

    init() {
        self.ollamaService = OllamaService()
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())
        do {
            try homeURL.startAccessingSecurityScopedResource()
        } catch {
            print("Failed to get file access permission: \(error)")
        }

        self.currentDirectory = homeURL
    }

    func executeShellCommand(_ command: String) {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCommand.isEmpty else { return }

        if trimmedCommand == "cd" || trimmedCommand.hasPrefix("cd ") {
            handleChangeDirectory(trimmedCommand)
            return
        }

        let block = CommandBlock(kind: .shell, command: trimmedCommand, workingDirectory: currentDirectory.path)
        blocks.append(block)
        scheduleLiveIntrospection(for: block)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                for try await event in self.shell.stream(trimmedCommand, currentDirectory: self.currentDirectory) {
                    switch event {
                    case .output(let chunk):
                        block.appendOutput(chunk)
                    case .finished(let exitCode):
                        block.finish(exitCode: exitCode)
                        if exitCode != 0 {
                            await self.introspect(block)
                        }
                    }
                }
            } catch {
                block.appendOutput(error.localizedDescription)
                block.finish(exitCode: -1)
            }
            // The stream ends without a finish event only when the task was
            // cancelled; markCancelled is a no-op on finished blocks.
            block.markCancelled()
            self.runningTasks[block.id] = nil
        }
        runningTasks[block.id] = task
    }

    func cancelExecution(of block: CommandBlock) {
        runningTasks[block.id]?.cancel()
        runningTasks[block.id] = nil
        block.markCancelled()
    }

    /// Live introspection: asks the local model to explain what a block is
    /// doing (or why it failed) from a snapshot of the output streamed so
    /// far. Works on blocks that are still running.
    func introspect(_ block: CommandBlock) async {
        guard !block.isIntrospecting else { return }
        block.isIntrospecting = true
        defer { block.isIntrospecting = false }

        do {
            block.insight = try await ollamaService.introspect(
                command: block.command,
                output: String(block.outputText.suffix(maxOutputCharactersPerBlock * 2)),
                isRunning: block.status.isRunning,
                exitCode: block.exitCode,
                terminalContext: contextWindow(excluding: block.id)
            )
        } catch {
            // Introspection is best effort: the terminal must keep working
            // when the local model is unavailable. The failure is already
            // visible in the Ollama debug logs.
        }
    }

    /// Auto-introspects a command that is still running after a while, so
    /// long-running blocks get a live "what is happening" insight.
    private func scheduleLiveIntrospection(for block: CommandBlock) {
        Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(self.liveIntrospectionDelay * 1_000_000_000))
            guard block.status.isRunning, block.insight == nil, !block.isIntrospecting else { return }
            await self.introspect(block)
        }
    }

    /// Serializes the most recent blocks — commands *and* their output — so
    /// the model sees the same window the user does.
    func contextWindow(excluding excludedId: UUID? = nil) -> String {
        var sections = ["Current directory: \(currentDirectory.path)"]
        for block in blocks.filter({ $0.id != excludedId }).suffix(maxContextBlocks) {
            sections.append(block.contextSnippet(maxOutputCharacters: maxOutputCharactersPerBlock))
        }
        return sections.joined(separator: "\n\n")
    }

    private func handleChangeDirectory(_ command: String) {
        let block = CommandBlock(kind: .shell, command: command, workingDirectory: currentDirectory.path)
        blocks.append(block)

        let components = command.split(separator: " ")
        guard components.count <= 2 else {
            block.appendOutput("cd: wrong number of arguments")
            block.finish(exitCode: 1)
            return
        }

        let targetPath = components.count == 2 ? String(components[1]) : "~"
        let targetURL: URL

        if targetPath == "~" || targetPath.hasPrefix("~/") {
            if let home = ProcessInfo.processInfo.environment["HOME"] {
                let expandedPath = targetPath.replacingOccurrences(of: "~", with: home)
                targetURL = URL(fileURLWithPath: expandedPath)
            } else {
                block.appendOutput("Unable to resolve home directory")
                block.finish(exitCode: 1)
                return
            }
        } else if targetPath == ".." {
            targetURL = currentDirectory.deletingLastPathComponent()
        } else if targetPath.hasPrefix("/") {
            targetURL = URL(fileURLWithPath: targetPath)
        } else {
            targetURL = currentDirectory.appendingPathComponent(targetPath)
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            block.appendOutput("cd: no such directory: \(targetPath)")
            block.finish(exitCode: 1)
            return
        }

        currentDirectory = targetURL
        block.appendOutput("Changed directory to: \(targetURL.path)")
        block.finish(exitCode: 0)
    }

    func executeAICommand(_ command: String) async {
        do {
            let suggestions = try await ollamaService.getSuggestions(for: command, terminalContext: contextWindow())
            if let suggestion = suggestions.first {
                executeShellCommand(suggestion.command)
            } else {
                let chatResponse = try await ollamaService.chat(message: command, terminalContext: contextWindow())
                appendAIBlock(command: command, response: chatResponse, exitCode: 0)
            }
        } catch {
            appendAIBlock(command: command, response: error.localizedDescription, exitCode: 1)
        }
    }

    private func appendAIBlock(command: String, response: String, exitCode: Int32) {
        let block = CommandBlock(kind: .ai, command: command, workingDirectory: currentDirectory.path)
        blocks.append(block)
        block.appendOutput(response)
        block.finish(exitCode: exitCode)
    }

    func getSuggestions(for input: String) async throws -> [CommandSuggestion] {
        let prompt = "Give me a unix command which results in what the user requests: '\(input)' Only return the unix command nothing else."
        return try await ollamaService.getSuggestions(for: prompt, terminalContext: contextWindow())
    }
}
