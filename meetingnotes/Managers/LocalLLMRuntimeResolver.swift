import Foundation

enum LocalLLMRuntimeError: LocalizedError {
    case missingBinary
    case missingModel
    case launchFailed(String)
    case serverUnavailable

    var errorDescription: String? {
        switch self {
        case .missingBinary:
            return "Local LLM runtime not found. Install `llama-server` or set a custom binary path in Settings."
        case .missingModel:
            return "Choose a local GGUF model in Settings before using live meeting chat."
        case .launchFailed(let message):
            return "Failed to start the local LLM runtime: \(message)"
        case .serverUnavailable:
            return "The local LLM runtime did not become ready in time."
        }
    }
}

enum LocalLLMRuntimeResolver {
    private static let bundledBinaryName = "llama-server"

    static func resolveConfiguration() throws -> LocalLLMConfiguration {
        let binaryPath = try resolveBinaryPath()
        let modelPath = try resolveModelPath()
        return LocalLLMConfiguration(
            binaryPath: binaryPath,
            modelPath: modelPath,
            qualityPreset: UserDefaultsManager.shared.localLLMQualityPresetEnum
        )
    }

    private static func resolveBinaryPath() throws -> String {
        let fileManager = FileManager.default

        let configuredPath = UserDefaultsManager.shared.localLLMBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configuredPath.isEmpty, fileManager.isExecutableFile(atPath: configuredPath) {
            return configuredPath
        }

        let environment = ProcessInfo.processInfo.environment
        if let override = environment["MEETINGNOTES_LLM_WORKER"], fileManager.isExecutableFile(atPath: override) {
            return override
        }

        if let bundledPath = Bundle.main.resourceURL?
            .appendingPathComponent("LocalLLM/\(bundledBinaryName)").path,
           fileManager.isExecutableFile(atPath: bundledPath) {
            return bundledPath
        }

        let commonPaths = [
            "/opt/homebrew/bin/llama-server",
            "/usr/local/bin/llama-server",
            "\(fileManager.currentDirectoryPath)/third_party/llama.cpp/build/bin/llama-server"
        ]
        if let match = commonPaths.first(where: { fileManager.isExecutableFile(atPath: $0) }) {
            return match
        }

        throw LocalLLMRuntimeError.missingBinary
    }

    private static func resolveModelPath() throws -> String {
        let fileManager = FileManager.default

        let configuredPath = UserDefaultsManager.shared.localLLMModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configuredPath.isEmpty, fileManager.fileExists(atPath: configuredPath) {
            return configuredPath
        }

        let environment = ProcessInfo.processInfo.environment
        if let override = environment["MEETINGNOTES_LLM_MODEL"], fileManager.fileExists(atPath: override) {
            return override
        }

        if let bundledPath = Bundle.main.resourceURL?
            .appendingPathComponent("LocalLLM/model.gguf").path,
           fileManager.fileExists(atPath: bundledPath) {
            return bundledPath
        }

        throw LocalLLMRuntimeError.missingModel
    }
}
