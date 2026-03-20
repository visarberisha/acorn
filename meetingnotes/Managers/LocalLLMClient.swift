import Foundation

private struct LocalLLMChatRequest: Encodable {
    struct Message: Encodable {
        let role: String
        let content: String
    }

    let model: String
    let messages: [Message]
    let temperature: Double
    let maxTokens: Int
    let stream: Bool

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case temperature
        case maxTokens = "max_tokens"
        case stream
    }
}

private struct LocalLLMChatStreamChunk: Decodable {
    struct Choice: Decodable {
        struct Delta: Decodable {
            let content: String?
            let reasoningContent: String?

            enum CodingKeys: String, CodingKey {
                case content
                case reasoningContent = "reasoning_content"
            }
        }

        let delta: Delta?
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case delta
            case finishReason = "finish_reason"
        }
    }

    let choices: [Choice]
}

final class LocalLLMClient {
    static let shared = LocalLLMClient()
    private static let serverStartupTimeout: TimeInterval = 90
    private static let serverPollIntervalNanoseconds: UInt64 = 500_000_000
    private static let generationRequestTimeout: TimeInterval = 30
    private static let generationResourceTimeout: TimeInterval = 60

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let lifecycleQueue = DispatchQueue(label: "acorn.local-llm.lifecycle")
    private let port: Int
    private let urlSession: URLSession

    private var process: Process?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var activeConfiguration: LocalLLMConfiguration?
    private var activeGenerationTask: Task<Void, Never>?

    private init() {
        let configuredPort = ProcessInfo.processInfo.environment["MEETINGNOTES_LLM_PORT"]
            .flatMap(Int.init(_:)) ?? 8089
        port = configuredPort

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = Self.generationRequestTimeout
        configuration.timeoutIntervalForResource = Self.generationResourceTimeout
        configuration.waitsForConnectivity = false
        urlSession = URLSession(configuration: configuration)
    }

    func stopSession() {
        lifecycleQueue.sync {
            tearDownRuntime()
        }
    }

    func cancelGeneration() {
        lifecycleQueue.async {
            self.activeGenerationTask?.cancel()
            self.activeGenerationTask = nil
        }
    }

    func generate(
        request: LocalLLMGenerationRequest,
        configuration: LocalLLMConfiguration
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let generationTask = Task {
                do {
                    try await self.ensureServerIsRunning(configuration: configuration)
                    try await self.streamResponse(for: request, continuation: continuation)
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            lifecycleQueue.sync {
                activeGenerationTask?.cancel()
                activeGenerationTask = generationTask
            }

            continuation.onTermination = { [weak self] _ in
                generationTask.cancel()
                self?.lifecycleQueue.async {
                    self?.activeGenerationTask = nil
                }
            }
        }
    }

    private func ensureServerIsRunning(configuration: LocalLLMConfiguration) async throws {
        try await withCheckedThrowingContinuation { continuation in
            lifecycleQueue.async {
                do {
                    if self.process?.isRunning == true, self.activeConfiguration == configuration {
                        continuation.resume(returning: ())
                        return
                    }

                    self.tearDownRuntime()
                    try self.launchServer(configuration: configuration)
                    self.activeConfiguration = configuration
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        try await waitUntilServerReady()
    }

    private func launchServer(configuration: LocalLLMConfiguration) throws {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: configuration.binaryPath)
        process.arguments = [
            "--model", configuration.modelPath,
            "--host", "127.0.0.1",
            "--port", "\(port)",
            "--ctx-size", "\(configuration.contextLength)",
            "--parallel", "1",
            "--n-gpu-layers", "999",
            "--jinja",
            "--reasoning", "off",
            "--no-warmup",
            "--no-webui"
        ]
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        process.terminationHandler = { process in
            print("🧠 Local LLM runtime exited with status \(process.terminationStatus)")
        }

        self.process = process
        self.stdoutPipe = stdoutPipe
        self.stderrPipe = stderrPipe
        configureOutputHandlers()

        do {
            try process.run()
        } catch {
            tearDownRuntime()
            throw LocalLLMRuntimeError.launchFailed(error.localizedDescription)
        }
    }

    private func tearDownRuntime() {
        activeGenerationTask?.cancel()
        activeGenerationTask = nil

        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil

        if process?.isRunning == true {
            process?.terminate()
            process?.waitUntilExit()
        }

        process = nil
        stdoutPipe = nil
        stderrPipe = nil
        stdoutBuffer = Data()
        stderrBuffer = Data()
        activeConfiguration = nil
    }

    private func configureOutputHandlers() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.consumeOutput(data, isError: false)
        }

        stderrPipe?.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.consumeOutput(data, isError: true)
        }
    }

    private func consumeOutput(_ data: Data, isError: Bool) {
        if isError {
            stderrBuffer.append(data)
        } else {
            stdoutBuffer.append(data)
        }

        guard let string = String(data: data, encoding: .utf8) else {
            return
        }

        for line in string.split(separator: "\n", omittingEmptySubsequences: true) {
            let prefix = isError ? "stderr" : "stdout"
            print("🧠 Local LLM \(prefix): \(line)")
        }
    }

    private func waitUntilServerReady() async throws {
        let deadline = Date().addingTimeInterval(Self.serverStartupTimeout)
        var lastErrorDescription: String?
        let readinessURLs = [
            URL(string: "http://127.0.0.1:\(port)/health")!,
            URL(string: "http://127.0.0.1:\(port)/v1/models")!
        ]

        while Date() < deadline {
            for url in readinessURLs {
                do {
                    let (_, response) = try await urlSession.data(from: url)
                    if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                        return
                    }
                    lastErrorDescription = "Readiness probe at \(url.path) returned status \((response as? HTTPURLResponse)?.statusCode ?? -1)"
                } catch {
                    lastErrorDescription = error.localizedDescription
                }
            }

            try await Task.sleep(nanoseconds: Self.serverPollIntervalNanoseconds)
        }

        let recentLogLine = latestRuntimeLogLine()
        throw LocalLLMRuntimeError.launchFailed(
            "The local LLM runtime did not become ready within \(Int(Self.serverStartupTimeout)) seconds."
                + (lastErrorDescription.map { " Last connection error: \($0)." } ?? "")
                + (recentLogLine.map { " Latest runtime log: \($0)" } ?? "")
        )
    }

    private func latestRuntimeLogLine() -> String? {
        lifecycleQueue.sync {
            let buffers = [stderrBuffer, stdoutBuffer]
            for buffer in buffers {
                guard let text = String(data: buffer, encoding: .utf8) else { continue }
                if let line = text
                    .split(separator: "\n", omittingEmptySubsequences: true)
                    .last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    return String(line)
                }
            }
            return nil
        }
    }

    private func streamResponse(
        for request: LocalLLMGenerationRequest,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body = LocalLLMChatRequest(
            model: "local-model",
            messages: request.messages.map { LocalLLMChatRequest.Message(role: $0.role.rawValue, content: $0.content) },
            temperature: request.temperature,
            maxTokens: request.maxTokens,
            stream: true
        )
        urlRequest.httpBody = try encoder.encode(body)

        urlRequest.timeoutInterval = Self.generationRequestTimeout

        let (bytes, response) = try await urlSession.bytes(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
            throw LocalLLMRuntimeError.serverUnavailable
        }

        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data: ") else { continue }

            let payload = String(line.dropFirst(6))
            if payload == "[DONE]" {
                continuation.finish()
                return
            }

            guard let data = payload.data(using: .utf8) else { continue }
            let chunk = try decoder.decode(LocalLLMChatStreamChunk.self, from: data)
            if let text = chunk.choices.first?.delta?.content, !text.isEmpty {
                continuation.yield(text)
            }

            if chunk.choices.first?.finishReason != nil {
                continuation.finish()
                return
            }
        }

        continuation.finish()
    }
}
