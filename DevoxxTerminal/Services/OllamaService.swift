import Foundation
import Combine

@MainActor
class OllamaService: ObservableObject {
    private let baseURL = "http://localhost:11434"
    private let model = "llama3.2"

    @Published private(set) var logs: [OllamaLog] = []

    // JSON Schema for command format
    private let commandSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "command": [
                "type": "string",
                "description": "The shell command to execute"
            ]
        ],
        "required": ["command"]
    ]

    func getLogs() -> [OllamaLog] {
        return logs
    }

    func addLog(_ log: OllamaLog) {
        logs.append(log)
    }

    func chat(message: String, terminalContext: String? = nil) async throws -> String {
        var systemPrompt = "You are a unix shell terminal service which returns the correct MacOS commands for the given user description"
        if let terminalContext, !terminalContext.isEmpty {
            systemPrompt += "\n\nRecent terminal session (commands and their output):\n\(terminalContext)"
        }

        addLog(OllamaLog(timestamp: Date(), type: .request, content: "Chat message: \(message)"))

        let content = try await performChat(messages: [
            ["role": "system", "content": systemPrompt],
            ["role": "user", "content": message]
        ], format: commandSchema)

        // Parse the JSON string response to extract command
        if let jsonData = content.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: String],
           let command = json["command"] {
            return command
        } else {
            addLog(OllamaLog(timestamp: Date(), type: .error, content: "No command in response"))
            throw OllamaError.invalidResponse
        }
    }

    /// Asks the local model to explain what a command is doing (or why it
    /// failed) based on the output captured so far. Used for Warp-style
    /// block introspection, including on commands that are still running.
    func introspect(command: String, output: String, isRunning: Bool, exitCode: Int32?, terminalContext: String? = nil) async throws -> String {
        let state: String
        if isRunning {
            state = "The command is STILL RUNNING; the output below is a live snapshot."
        } else if let exitCode, exitCode != 0 {
            state = "The command FAILED with exit code \(exitCode)."
        } else {
            state = "The command completed successfully."
        }

        var systemPrompt = """
        You are an expert macOS terminal assistant embedded in a terminal application. \
        Analyse the command and its output, then answer in at most three short sentences of plain text. \
        If the command failed, explain why and suggest a fix. \
        If it is still running, explain what it is doing and whether it looks healthy or stuck.
        """
        if let terminalContext, !terminalContext.isEmpty {
            systemPrompt += "\n\nEarlier terminal session for context:\n\(terminalContext)"
        }

        let userPrompt = """
        \(state)

        Command:
        \(command)

        Output:
        \(output.isEmpty ? "(no output yet)" : output)
        """

        addLog(OllamaLog(timestamp: Date(), type: .request, content: "Introspect: \(command)"))

        return try await performChat(messages: [
            ["role": "system", "content": systemPrompt],
            ["role": "user", "content": userPrompt]
        ], format: nil)
    }

    private func performChat(messages: [[String: String]], format: [String: Any]?) async throws -> String {
        var payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": false
        ]
        if let format {
            payload["format"] = format
        }

        guard let url = URL(string: "\(baseURL)/api/chat") else {
            let error = "Invalid URL: \(baseURL)/api/chat"
            addLog(OllamaLog(timestamp: Date(), type: .error, content: error))
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let response = try JSONDecoder().decode(ChatResponse.self, from: data)
            let content = response.message.content
            addLog(OllamaLog(timestamp: Date(), type: .response, content: content))
            return content
        } catch {
            addLog(OllamaLog(timestamp: Date(), type: .error, content: error.localizedDescription))
            throw error
        }
    }

    func getSuggestions(for input: String, terminalContext: String? = nil) async throws -> [CommandSuggestion] {
        var prompt = ""
        if let terminalContext, !terminalContext.isEmpty {
            prompt += "Recent terminal session (commands and their output):\n\(terminalContext)\n\n"
        }
        prompt += "Give me a unix command which results in what the user requests: '\(input)' Return only the command in JSON format"

        let payload: [String: Any] = [
            "model": model,
            "prompt": prompt,
            "format": commandSchema,
            "stream": false
        ]

        addLog(OllamaLog(timestamp: Date(), type: .request, content: "Prompt: \(prompt)"))

        guard let url = URL(string: "\(baseURL)/api/generate") else {
            let error = "Invalid URL: \(baseURL)/api/generate"
            addLog(OllamaLog(timestamp: Date(), type: .error, content: error))
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let ollamaResponse = try JSONDecoder().decode(OllamaResponse.self, from: data)
            addLog(OllamaLog(timestamp: Date(), type: .response, content: ollamaResponse.response))

            // Parse the JSON string response to extract command
            if let jsonData = ollamaResponse.response.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: String],
               let command = json["command"] {
                return [CommandSuggestion(command: command, description: "Generated command")]
            } else {
                throw OllamaError.noCommandsReturned
            }
        } catch {
            addLog(OllamaLog(timestamp: Date(), type: .error, content: error.localizedDescription))
            throw error
        }
    }
}
