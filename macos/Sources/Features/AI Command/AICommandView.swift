import SwiftUI
import GhosttyKit

/// View for the AI command generation prompt overlay.
struct AICommandView: View {
    @Binding var isPresented: Bool
    var surfaceView: Ghostty.SurfaceView
    var backgroundColor: Color = Color(nsColor: .windowBackgroundColor)
    var ghostty: Ghostty.App

    @State private var prompt = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @FocusState private var isTextFieldFocused: Bool

    var body: some View {
        let scheme: ColorScheme = if OSColor(backgroundColor).isLightColor {
            .light
        } else {
            .dark
        }

        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                Image(systemName: "sparkles")
                    .foregroundColor(.secondary)
                Text("Generate Command with AI")
                    .font(.headline)
                Spacer()
                Button(action: { isPresented = false }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            // Input field
            HStack {
                TextField("Describe what you want to do...", text: $prompt)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($isTextFieldFocused)
                    .onSubmit {
                        generateCommand()
                    }
                    .disabled(isLoading)

                if isLoading {
                    ProgressView()
                        .scaleEffect(0.7)
                        .frame(width: 20, height: 20)
                } else {
                    Button(action: generateCommand) {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 18))
                    }
                    .buttonStyle(.plain)
                    .disabled(prompt.isEmpty)
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))
            .cornerRadius(8)
            .padding(.horizontal, 16)

            // Error message
            if let errorMessage = errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
            }

            // Help text
            Text("Press Enter to generate. The command will be inserted into your terminal.")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
        }
        .frame(width: 500)
        .background(backgroundColor)
        .cornerRadius(12)
        .shadow(color: .black.opacity(0.2), radius: 20, x: 0, y: 10)
        .preferredColorScheme(scheme)
        .onAppear {
            errorMessage = nil
            // Delay focus slightly so the view is fully laid out first;
            // setting @FocusState synchronously in onAppear is unreliable.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isTextFieldFocused = true
            }
        }
    }

    private func generateCommand() {
        guard !prompt.isEmpty else { return }
        guard !isLoading else { return }

        isLoading = true
        errorMessage = nil

        // Get AI configuration
        guard let provider = ghostty.config.aiProvider else {
            errorMessage = "AI provider not configured. Set 'ai-provider' in your config."
            isLoading = false
            return
        }

        // Run AI request in background
        Task {
            do {
                let command = try await requestAICommand(
                    prompt: prompt,
                    provider: provider,
                    endpoint: ghostty.config.aiEndpoint,
                    model: ghostty.config.aiModel,
                    systemPrompt: ghostty.config.aiSystemPrompt,
                    maxTokens: ghostty.config.aiMaxTokens
                )

                await MainActor.run {
                    insertCommand(command)
                    isPresented = false
                }
            } catch let error as AIError {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = "Request failed: \(error.localizedDescription)"
                    isLoading = false
                }
            }
        }
    }

    private func insertCommand(_ command: String) {
        // Insert the generated command into the terminal
        // This uses the same pattern as clipboard paste
        ghostty_surface_text(
            surfaceView.surface,
            command,
            UInt(command.utf8.count)
        )
    }
}

// MARK: - AI Request

enum AIError: LocalizedError {
    case noApiKey(String)
    case noEndpoint
    case requestFailed(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .noApiKey(let envVar):
            return "API key not found. Set \(envVar) environment variable."
        case .noEndpoint:
            return "No API endpoint configured."
        case .requestFailed(let message):
            return message
        case .invalidResponse:
            return "Invalid response from AI provider."
        }
    }
}

enum AIProvider: String {
    case openai
    case anthropic
    case ollama
    case custom

    var defaultEndpoint: String? {
        switch self {
        case .openai: return "https://api.openai.com/v1/chat/completions"
        case .anthropic: return "https://api.anthropic.com/v1/messages"
        case .ollama: return "http://localhost:11434/api/generate"
        case .custom: return nil
        }
    }

    var defaultModel: String? {
        switch self {
        case .openai: return "gpt-4o-mini"
        case .anthropic: return "claude-sonnet-4-20250514"
        case .ollama: return "codellama"
        case .custom: return nil
        }
    }

    var apiKeyEnvVar: String? {
        switch self {
        case .openai: return "OPENAI_API_KEY"
        case .anthropic: return "ANTHROPIC_API_KEY"
        case .ollama: return nil
        case .custom: return "AI_API_KEY"
        }
    }

    var requiresApiKey: Bool {
        self != .ollama
    }
}

private func requestAICommand(
    prompt: String,
    provider: AIProvider,
    endpoint: String?,
    model: String?,
    systemPrompt: String?,
    maxTokens: UInt32
) async throws -> String {
    // Determine endpoint
    guard let url = endpoint ?? provider.defaultEndpoint else {
        throw AIError.noEndpoint
    }

    // Check for API key.
    // Try ProcessInfo first (works when launched from terminal), then
    // fall back to reading from the user's shell (needed when launched
    // from Dock/Xcode since GUI apps don't inherit shell env vars).
    var apiKey: String?
    if let envVar = provider.apiKeyEnvVar {
        apiKey = ProcessInfo.processInfo.environment[envVar]
            ?? shellEnvironmentValue(envVar)
        if provider.requiresApiKey && apiKey == nil {
            throw AIError.noApiKey(envVar)
        }
    }

    // Build the system prompt
    let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "bash"
    let osName = "macOS"
    let basePrompt = """
        You are a shell command generator. Output ONLY the command, no explanation.
        Rules:
        - Prefer portable POSIX commands when possible
        - Include safety flags for destructive operations (-i for rm, etc.)
        - Never output dangerous commands (rm -rf /, fork bombs, etc.)
        - Output only the command, nothing else
        Current shell: \(shell), OS: \(osName)
        """
    let fullSystemPrompt = systemPrompt.map { "\($0)\n\(basePrompt)" } ?? basePrompt

    // Determine model
    let modelName = model ?? provider.defaultModel ?? "default"

    // Build request body
    let body: Data
    switch provider {
    case .openai, .custom:
        body = try buildOpenAIBody(prompt: prompt, model: modelName, systemPrompt: fullSystemPrompt, maxTokens: maxTokens)
    case .anthropic:
        body = try buildAnthropicBody(prompt: prompt, model: modelName, systemPrompt: fullSystemPrompt, maxTokens: maxTokens)
    case .ollama:
        body = try buildOllamaBody(prompt: prompt, model: modelName, systemPrompt: fullSystemPrompt)
    }

    // Create request
    var request = URLRequest(url: URL(string: url)!)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")

    // Add authorization header
    if let apiKey = apiKey {
        switch provider {
        case .openai, .custom:
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        case .anthropic:
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .ollama:
            break
        }
    }

    request.httpBody = body

    // Make request
    let (data, response) = try await URLSession.shared.data(for: request)

    guard let httpResponse = response as? HTTPURLResponse else {
        throw AIError.invalidResponse
    }

    if httpResponse.statusCode != 200 {
        let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
        throw AIError.requestFailed("HTTP \(httpResponse.statusCode): \(errorBody)")
    }

    // Parse response
    return try parseResponse(data: data, provider: provider)
}

private func buildOpenAIBody(prompt: String, model: String, systemPrompt: String, maxTokens: UInt32) throws -> Data {
    let body: [String: Any] = [
        "model": model,
        "max_tokens": maxTokens,
        "messages": [
            ["role": "system", "content": systemPrompt],
            ["role": "user", "content": prompt]
        ]
    ]
    return try JSONSerialization.data(withJSONObject: body)
}

private func buildAnthropicBody(prompt: String, model: String, systemPrompt: String, maxTokens: UInt32) throws -> Data {
    let body: [String: Any] = [
        "model": model,
        "max_tokens": maxTokens,
        "system": systemPrompt,
        "messages": [
            ["role": "user", "content": prompt]
        ]
    ]
    return try JSONSerialization.data(withJSONObject: body)
}

private func buildOllamaBody(prompt: String, model: String, systemPrompt: String) throws -> Data {
    let body: [String: Any] = [
        "model": model,
        "system": systemPrompt,
        "prompt": prompt,
        "stream": false
    ]
    return try JSONSerialization.data(withJSONObject: body)
}

/// Reads an environment variable from the user's default shell.
/// This is needed because macOS GUI apps don't inherit shell environment
/// variables when launched from the Dock or Xcode.
private func shellEnvironmentValue(_ key: String) -> String? {
    let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: shell)
    process.arguments = ["-ilc", "printf %s \"$\(key)\""]
    // Silence any shell startup noise
    process.standardError = FileHandle.nullDevice

    let pipe = Pipe()
    process.standardOutput = pipe

    do {
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty ?? true) ? nil : value
    } catch {
        return nil
    }
}

private func parseResponse(data: Data, provider: AIProvider) throws -> String {
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw AIError.invalidResponse
    }

    switch provider {
    case .openai, .custom:
        // OpenAI format: {"choices":[{"message":{"content":"..."}}]}
        guard let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw AIError.invalidResponse
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)

    case .anthropic:
        // Anthropic format: {"content":[{"type":"text","text":"..."}]}
        guard let content = json["content"] as? [[String: Any]],
              let first = content.first,
              let text = first["text"] as? String else {
            throw AIError.invalidResponse
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)

    case .ollama:
        // Ollama format: {"response":"..."}
        guard let response = json["response"] as? String else {
            throw AIError.invalidResponse
        }
        return response.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
