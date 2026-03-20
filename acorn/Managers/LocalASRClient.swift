import Foundation

struct LocalASREvent: Decodable {
    let type: String
    let source: String?
    let text: String?
    let isFinal: Bool?
    let message: String?
    let engine: String?
}

private struct StartSessionCommand: Encodable {
    let type = "start_session"
    let modelPath: String

    enum CodingKeys: String, CodingKey {
        case type
        case modelPath = "model_path"
    }
}

private struct PushAudioCommand: Encodable {
    let type = "push_frame"
    let source: String
    let pcm16: String
    let sampleRate: Int
    let channels: Int
    let frameCount: Int
    let sequence: UInt64
    let hostTimeNs: UInt64

    enum CodingKeys: String, CodingKey {
        case type
        case source
        case pcm16
        case sampleRate = "sample_rate"
        case channels
        case frameCount = "frame_count"
        case sequence
        case hostTimeNs = "host_time_ns"
    }
}

private struct StopSessionCommand: Encodable {
    let type = "stop_session"
}

private struct ResetProcessingCommand: Encodable {
    let type = "reset_processing"
    let reason: String
}

enum LocalASRRuntimeError: LocalizedError {
    case workerNotFound
    case modelNotFound
    case failedToLaunch(String)
    case failedToWrite(String)

    var errorDescription: String? {
        switch self {
        case .workerNotFound:
            return "Local ASR worker not found. Build the Rust worker and bundle it with the app before recording."
        case .modelNotFound:
            return "Bundled Parakeet model files were not found. Add the local model assets before recording."
        case .failedToLaunch(let message):
            return "Failed to launch local ASR worker: \(message)"
        case .failedToWrite(let message):
            return "Failed to send audio to local ASR worker: \(message)"
        }
    }
}

enum LocalASRRuntimeResolver {
    private static let workerName = "acorn-asr-worker"
    private static let modelDirectoryName = "realtime_eou_120m-v1-onnx"

    static func resolveWorkerURL() throws -> URL {
        let fileManager = FileManager.default

        if let override = ProcessInfo.processInfo.environment["ACORN_ASR_WORKER"], !override.isEmpty {
            let url = URL(fileURLWithPath: override)
            if fileManager.isExecutableFile(atPath: url.path) {
                return url
            }
        }

        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("LocalASR/\(workerName)"),
           fileManager.isExecutableFile(atPath: bundled.path) {
            return bundled
        }

        let devPath = URL(fileURLWithPath: fileManager.currentDirectoryPath)
            .appendingPathComponent("asr-worker/target/release/\(workerName)")
        if fileManager.isExecutableFile(atPath: devPath.path) {
            return devPath
        }

        throw LocalASRRuntimeError.workerNotFound
    }

    static func resolveModelDirectoryURL() throws -> URL {
        let fileManager = FileManager.default

        if let override = ProcessInfo.processInfo.environment["ACORN_ASR_MODEL_DIR"], !override.isEmpty {
            let url = URL(fileURLWithPath: override)
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return url
            }
        }

        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("LocalASR/\(modelDirectoryName)") {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: bundled.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return bundled
            }
        }

        let devPath = URL(fileURLWithPath: fileManager.currentDirectoryPath)
            .appendingPathComponent("asr-worker/models/\(modelDirectoryName)")
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: devPath.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return devPath
        }

        throw LocalASRRuntimeError.modelNotFound
    }
}

final class LocalASRClient {
    private let workQueue = DispatchQueue(label: "owen.acorn.local-asr-client")
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()

    var onEvent: ((LocalASREvent) -> Void)?
    var onError: ((String) -> Void)?

    func startSession() throws {
        if let process, process.isRunning {
            return
        }

        let workerURL = try LocalASRRuntimeResolver.resolveWorkerURL()
        let modelURL = try LocalASRRuntimeResolver.resolveModelDirectoryURL()

        let process = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.executableURL = workerURL
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        process.terminationHandler = { [weak self] process in
            DispatchQueue.main.async {
                self?.onError?("Local ASR worker exited unexpectedly with status \(process.terminationStatus).")
            }
        }

        self.process = process
        self.stdinPipe = stdinPipe
        self.stdoutPipe = stdoutPipe
        self.stderrPipe = stderrPipe

        configureReadHandlers(stdoutPipe: stdoutPipe, stderrPipe: stderrPipe)

        do {
            try process.run()
            try send(StartSessionCommand(modelPath: modelURL.path))
        } catch {
            cleanup()
            throw LocalASRRuntimeError.failedToLaunch(error.localizedDescription)
        }
    }

    func pushFrame(
        _ data: Data,
        source: AudioSource,
        sampleRate: Int,
        channels: Int,
        frameCount: Int,
        sequence: UInt64,
        hostTimeNs: UInt64
    ) {
        workQueue.async { [weak self] in
            guard let self else { return }

            do {
                try self.send(
                    PushAudioCommand(
                        source: source.rawValue,
                        pcm16: data.base64EncodedString(),
                        sampleRate: sampleRate,
                        channels: channels,
                        frameCount: frameCount,
                        sequence: sequence,
                        hostTimeNs: hostTimeNs
                    )
                )
            } catch {
                DispatchQueue.main.async {
                    self.onError?(error.localizedDescription)
                }
            }
        }
    }

    func resetProcessing(reason: String) {
        workQueue.async { [weak self] in
            guard let self, self.process?.isRunning == true else { return }

            do {
                try self.send(ResetProcessingCommand(reason: reason))
            } catch {
                DispatchQueue.main.async {
                    self.onError?(error.localizedDescription)
                }
            }
        }
    }

    func stopSession() {
        if process?.isRunning == true {
            do {
                try send(StopSessionCommand())
            } catch {
                DispatchQueue.main.async {
                    self.onError?(error.localizedDescription)
                }
            }

            stdinPipe?.fileHandleForWriting.closeFile()
            process?.waitUntilExit()
        }

        cleanup()
    }

    private func send<T: Encodable>(_ command: T) throws {
        guard let inputHandle = stdinPipe?.fileHandleForWriting else {
            throw LocalASRRuntimeError.failedToWrite("The worker stdin pipe is not available.")
        }

        do {
            let payload = try encoder.encode(command)
            inputHandle.write(payload)
            inputHandle.write(Data([0x0A]))
        } catch {
            throw LocalASRRuntimeError.failedToWrite(error.localizedDescription)
        }
    }

    private func configureReadHandlers(stdoutPipe: Pipe, stderrPipe: Pipe) {
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.consumeStdout(data)
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.consumeStderr(data)
        }
    }

    private func consumeStdout(_ data: Data) {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.stdoutBuffer.append(data)
            self.drain(buffer: &self.stdoutBuffer, isStdErr: false)
        }
    }

    private func consumeStderr(_ data: Data) {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.stderrBuffer.append(data)
            self.drain(buffer: &self.stderrBuffer, isStdErr: true)
        }
    }

    private func drain(buffer: inout Data, isStdErr: Bool) {
        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.prefix(upTo: newlineIndex)
            buffer.removeSubrange(...newlineIndex)

            guard !lineData.isEmpty else { continue }
            let line = String(decoding: lineData, as: UTF8.self)

            if isStdErr {
                print("Local ASR stderr: \(line)")
                continue
            }

            if let event = try? decoder.decode(LocalASREvent.self, from: Data(lineData)) {
                DispatchQueue.main.async {
                    self.onEvent?(event)
                }
            } else {
                DispatchQueue.main.async {
                    self.onError?("Received malformed ASR worker output: \(line)")
                }
            }
        }
    }

    private func cleanup() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil

        stdoutBuffer.removeAll(keepingCapacity: false)
        stderrBuffer.removeAll(keepingCapacity: false)
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        stderrPipe = nil
    }
}
