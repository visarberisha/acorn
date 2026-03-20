// AudioManager.swift
// Unified audio manager for microphone and system audio capture

import AVFoundation
import Combine
import Foundation
import OSLog
import SwiftUI

private struct AudioFrameAccumulator {
    private static let frameDurationNs: UInt64 = 10_000_000

    let sampleRate: Int
    let channels: Int
    let frameCount: Int

    private(set) var nextSequence: UInt64 = 0
    private var pendingPCM16 = Data()
    private var pendingHostTimeNs: UInt64?

    init(sampleRate: Int, channels: Int, frameCount: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.frameCount = frameCount
    }

    var frameByteCount: Int {
        frameCount * channels * MemoryLayout<Int16>.size
    }

    mutating func reset() {
        nextSequence = 0
        pendingPCM16.removeAll(keepingCapacity: true)
        pendingHostTimeNs = nil
    }

    mutating func append(_ pcm16: Data, hostTimeNs: UInt64) -> [(data: Data, sequence: UInt64, hostTimeNs: UInt64)] {
        guard !pcm16.isEmpty else { return [] }

        if pendingPCM16.isEmpty {
            pendingHostTimeNs = hostTimeNs
        }

        pendingPCM16.append(pcm16)

        var frames: [(data: Data, sequence: UInt64, hostTimeNs: UInt64)] = []
        while pendingPCM16.count >= frameByteCount {
            let frame = pendingPCM16.prefix(frameByteCount)
            let frameHostTimeNs = pendingHostTimeNs ?? hostTimeNs
            frames.append((Data(frame), nextSequence, frameHostTimeNs))
            nextSequence += 1
            pendingPCM16.removeFirst(frameByteCount)
            pendingHostTimeNs = pendingPCM16.isEmpty ? nil : frameHostTimeNs + Self.frameDurationNs
        }

        return frames
    }
}

/// Manages audio capture from microphone and system audio and handles local streaming transcription.
@MainActor
class AudioManager: NSObject, ObservableObject {
    static let shared = AudioManager()

    private static let aecSampleRate = 48_000
    private static let aecChannels = 1
    private static let aecFrameCount = 480

    @Published var transcriptChunks: [TranscriptChunk] = []
    @Published var isRecording = false
    @Published var errorMessage: String?
    @Published var micAudioLevel: Float = 0.0
    @Published var systemAudioLevel: Float = 0.0

    private var audioEngine = AVAudioEngine()
    private let localASRClient = LocalASRClient()

    private var processTap: ProcessTap?
    private let audioProcessController = AudioProcessController()
    private let permission = AudioRecordingPermission()
    private let tapQueue = DispatchQueue(label: "io.acorn.audiotap", qos: .userInitiated)
    private var isTapActive = false
    private var isRestartingSystemTap = false

    private var micRetryCount = 0
    private let maxMicRetries = 3
    private var currentInterim: [AudioSource: String] = [.mic: "", .system: ""]
    private var pendingTurnBreak = false
    private var currentRecordingSegmentID: UUID?
    private var cancellables = Set<AnyCancellable>()
    private var debugAudioPacketCount: [AudioSource: Int] = [.mic: 0, .system: 0]
    private var debugLastAudioLogAt: [AudioSource: Date] = [:]
    private var frameAccumulators: [AudioSource: AudioFrameAccumulator] = [
        .mic: AudioFrameAccumulator(
            sampleRate: AudioManager.aecSampleRate,
            channels: AudioManager.aecChannels,
            frameCount: AudioManager.aecFrameCount
        ),
        .system: AudioFrameAccumulator(
            sampleRate: AudioManager.aecSampleRate,
            channels: AudioManager.aecChannels,
            frameCount: AudioManager.aecFrameCount
        )
    ]

    private override init() {
        super.init()

        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            self?.handleAudioEngineConfigurationChange()
        }

        audioProcessController.activate()

        NSWorkspace.shared.publisher(for: \.runningApplications)
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isTapActive else { return }

                print("🎤 Running applications changed, checking if tap restart is needed.")
                Task {
                    await self.restartSystemAudioTapIfNeeded()
                }
            }
            .store(in: &cancellables)

        localASRClient.onEvent = { [weak self] event in
            self?.handleLocalASREvent(event)
        }

        localASRClient.onError = { [weak self] message in
            self?.handleLocalASRError(message)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func startRecording() {
        print("Starting recording...")
        errorMessage = nil
        stopRecordingInternal()
        resetInterimState(preservingExistingTranscript: true)
        resetAudioFrameAccumulators()
        pendingTurnBreak = true
        currentRecordingSegmentID = UUID()

        do {
            try localASRClient.startSession()
        } catch {
            let errorMsg = error.localizedDescription
            print("❌ Failed to start local ASR worker: \(errorMsg)")
            errorMessage = errorMsg
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.startMicrophoneTap()
            Task {
                await self.startSystemAudioTap()
            }
        }
    }

    private func stopRecordingInternal() {
        print("Internal cleanup...")

        if isTapActive {
            processTap?.invalidate()
            processTap = nil
            isTapActive = false
            print("System audio tap invalidated")
        }

        cleanupAudioEngine()
        resetAudioFrameAccumulators()
        localASRClient.stopSession()
        print("Internal cleanup completed")
    }

    private func restartMicrophone() {
        guard isRecording, micRetryCount < maxMicRetries else { return }

        print("🔄 Restarting microphone capture (attempt \(micRetryCount + 1))")
        micRetryCount += 1
        cleanupAudioEngine()

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.startMicrophoneTap()
        }
    }

    private func startMicrophoneTap() {
        print("🎤 Starting microphone tap...")

        do {
            let inputNode = audioEngine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)

            guard let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: Double(Self.aecSampleRate),
                channels: AVAudioChannelCount(Self.aecChannels),
                interleaved: false
            ) else {
                print("❌ Failed to create target audio format for mic tap")
                restartMicrophone()
                return
            }

            guard let converter = AVAudioConverter(from: recordingFormat, to: targetFormat) else {
                print("❌ Failed to create audio converter for mic tap")
                restartMicrophone()
                return
            }

            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, time in
                guard let self else { return }

                guard buffer.frameLength > 0, buffer.floatChannelData != nil else {
                    print("❌ Invalid mic buffer detected - restarting")
                    self.restartMicrophone()
                    return
                }

                if let ch = buffer.floatChannelData?[0] {
                    let frameCount = Int(buffer.frameLength)
                    let samples = UnsafeBufferPointer(start: ch, count: frameCount)
                    let rms = sqrt(samples.map { $0 * $0 }.reduce(0, +) / Float(frameCount))

                    DispatchQueue.main.async {
                        self.micAudioLevel = rms
                        AudioLevelManager.shared.updateMicLevel(rms)
                    }
                }

                self.processAudioBuffer(
                    buffer,
                    converter: converter,
                    targetFormat: targetFormat,
                    source: .mic,
                    hostTimeNs: self.resolveHostTimeNs(from: time)
                )
            }

            audioEngine.prepare()
            try audioEngine.start()
            print("✅ Microphone tap started successfully")
            micRetryCount = 0
        } catch {
            print("❌ Failed to start microphone tap: \(error)")
            restartMicrophone()
        }
    }

    private func cleanupAudioEngine() {
        print("🧹 Cleaning up audio engine...")

        if audioEngine.isRunning {
            audioEngine.stop()
            print("⏹️ Audio engine stopped")
        }

        let inputNode = audioEngine.inputNode
        inputNode.removeTap(onBus: 0)
        print("🔇 Input tap removed")

        audioEngine.reset()
        print("🔄 Audio engine reset")

        audioEngine = AVAudioEngine()
        print("✨ Fresh audio engine created")
    }

    private func startSystemAudioTap(isRestart: Bool = false) async {
        print(isRestart ? "🎧 Restarting system audio tap logic..." : "🎧 Starting system audio tap for the first time...")

        if !isRestart {
            guard await checkSystemAudioPermissions() else {
                let errorMsg = "System audio recording permission denied."
                print("❌ \(errorMsg)")
                errorMessage = errorMsg
                return
            }
        }

        let allProcessObjectIDs = audioProcessController.processes.map { $0.objectID }
        let activeProcessNames = audioProcessController.processes
            .filter(\.audioActive)
            .map(\.name)
        if allProcessObjectIDs.isEmpty {
            print("⚠️ No audio-producing processes found. System audio tap might not capture anything.")
        } else {
            print("🎧 System audio tap targeting \(allProcessObjectIDs.count) processes. Active audio apps: \(activeProcessNames)")
        }

        let target = TapTarget.systemAudio(processObjectIDs: allProcessObjectIDs)
        let newTap = ProcessTap(target: target)
        newTap.activate()

        if let tapError = newTap.errorMessage {
            let errorMsg = "Failed to activate system audio tap: \(tapError)"
            print("❌ \(errorMsg)")
            errorMessage = errorMsg
            if !isRestart { stopRecording() }
            return
        }

        processTap = newTap
        isTapActive = true

        do {
            try startTapIO(newTap)

            if !isRestart {
                isRecording = true
                AudioLevelManager.shared.updateRecordingState(true)
            }
            print("✅ System audio tap started successfully (isRestart: \(isRestart))")
        } catch {
            let errorMsg = "Failed to start system audio tap IO: \(error.localizedDescription)"
            print("❌ \(errorMsg)")
            errorMessage = errorMsg
            newTap.invalidate()
            isTapActive = false
            if !isRestart { stopRecording() }
        }
    }

    private func restartSystemAudioTapIfNeeded() async {
        let newProcessObjectIDs = Set(audioProcessController.processes.map { $0.objectID })
        let currentProcessObjectIDs: Set<AudioObjectID>

        if case .systemAudio(let processObjectIDs) = processTap?.target {
            currentProcessObjectIDs = Set(processObjectIDs)
        } else {
            currentProcessObjectIDs = []
        }

        if newProcessObjectIDs != currentProcessObjectIDs {
            print("Process list has changed. Restarting system audio tap.")
            await restartSystemAudioTap()
        } else {
            print("Process list is the same. No restart needed.")
        }
    }

    private func restartSystemAudioTap() async {
        print("🔄 Restarting system audio tap...")

        guard isRecording else {
            print("Recording was stopped, aborting tap restart.")
            return
        }

        isRestartingSystemTap = true
        defer { isRestartingSystemTap = false }
        localASRClient.resetProcessing(reason: "system_tap_restart")

        if isTapActive {
            processTap?.invalidate()
            processTap = nil
            isTapActive = false
            print("System audio tap invalidated for restart.")
        }

        try? await Task.sleep(for: .milliseconds(250))

        guard isRecording else {
            print("Recording was stopped during tap restart. Aborting.")
            return
        }

        await startSystemAudioTap(isRestart: true)
    }

    private func checkSystemAudioPermissions() async -> Bool {
        if permission.status == .authorized {
            return true
        }

        permission.request()

        for _ in 0..<10 {
            if permission.status == .authorized {
                return true
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }

        return permission.status == .authorized
    }

    private func startTapIO(_ tap: ProcessTap) throws {
        guard var streamDescription = tap.tapStreamDescription else {
            throw NSError(
                domain: "AudioManager",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to get audio format from tap."]
            )
        }

        guard let format = AVAudioFormat(streamDescription: &streamDescription) else {
            throw NSError(
                domain: "AudioManager",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to create AVAudioFormat from tap."]
            )
        }

        try tap.run(on: tapQueue) { [weak self] _, inInputData, inInputTime, _, _ in
            guard let self,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inInputData, deallocator: nil) else {
                return
            }

            let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: Double(Self.aecSampleRate),
                channels: AVAudioChannelCount(Self.aecChannels),
                interleaved: false
            )!

            guard let converter = AVAudioConverter(from: format, to: targetFormat) else {
                return
            }

            if let ch = buffer.floatChannelData?[0] {
                let frameCount = Int(buffer.frameLength)
                let samples = UnsafeBufferPointer(start: ch, count: frameCount)
                let rms = sqrt(samples.map { $0 * $0 }.reduce(0, +) / Float(frameCount))

                DispatchQueue.main.async {
                    self.systemAudioLevel = rms
                    AudioLevelManager.shared.updateSystemLevel(rms)
                }
            }

                self.processAudioBuffer(
                    buffer,
                    converter: converter,
                    targetFormat: targetFormat,
                    source: .system,
                    hostTimeNs: self.resolveHostTimeNs(from: inInputTime.pointee.mHostTime)
                )
        } invalidationHandler: { [weak self] _ in
            guard let self else { return }
            print("Audio tap was invalidated.")

            if !self.isRestartingSystemTap {
                print("Tap invalidated unexpectedly. Restarting system audio tap.")
                Task {
                    await self.restartSystemAudioTap()
                }
            } else {
                print("Tap invalidated as part of a restart. Not stopping recording.")
            }
        }
    }

    func stopRecording() {
        finalizePendingTranscriptChunks()
        isRecording = false
        AudioLevelManager.shared.updateRecordingState(false)
        print("Stopping recording...")

        micAudioLevel = 0.0
        systemAudioLevel = 0.0
        AudioLevelManager.shared.updateMicLevel(0.0)
        AudioLevelManager.shared.updateSystemLevel(0.0)

        if isTapActive {
            processTap?.invalidate()
            processTap = nil
            isTapActive = false
            print("System audio tap invalidated")
        }

        cleanupAudioEngine()
        micRetryCount = 0
        resetAudioFrameAccumulators()
        localASRClient.stopSession()
        resetInterimState(preservingExistingTranscript: true)
        pendingTurnBreak = false
        currentRecordingSegmentID = nil
        print("Recording stopped")
    }

    private func finalizePendingTranscriptChunks() {
        transcriptChunks = transcriptChunks.map { chunk in
            guard !chunk.isFinal else { return chunk }
            return TranscriptChunk(
                id: chunk.id,
                timestamp: chunk.timestamp,
                source: chunk.source,
                text: chunk.text,
                isFinal: true,
                startsNewTurn: chunk.startsNewTurn,
                recordingSegmentID: chunk.recordingSegmentID
            )
        }
        currentInterim = [.mic: "", .system: ""]
    }

    private func resetInterimState(preservingExistingTranscript: Bool) {
        currentInterim = [.mic: "", .system: ""]

        guard preservingExistingTranscript else {
            transcriptChunks = []
            return
        }

        transcriptChunks.removeAll { !$0.isFinal }
    }

    private func processAudioBuffer(
        _ buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat,
        source: AudioSource,
        hostTimeNs: UInt64
    ) {
        let processBuffer = buffer

        let outputFrameCapacity = AVAudioFrameCount(
            Double(processBuffer.frameLength) * targetFormat.sampleRate / processBuffer.format.sampleRate
        )
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputFrameCapacity) else {
            return
        }

        var error: NSError?
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            outStatus.pointee = .haveData
            return processBuffer
        }

        guard status == .haveData, error == nil else {
            return
        }

        guard let channelData = outputBuffer.int16ChannelData?[0] else {
            return
        }

        let frameCount = Int(outputBuffer.frameLength)
        let data = Data(bytes: channelData, count: frameCount * 2)
        debugLogAudioPacket(source: source, frameCount: frameCount, channelData: channelData)

        guard var accumulator = frameAccumulators[source] else {
            return
        }

        let frames = accumulator.append(data, hostTimeNs: hostTimeNs)
        frameAccumulators[source] = accumulator

        for frame in frames {
            localASRClient.pushFrame(
                frame.data,
                source: source,
                sampleRate: Self.aecSampleRate,
                channels: Self.aecChannels,
                frameCount: Self.aecFrameCount,
                sequence: frame.sequence,
                hostTimeNs: frame.hostTimeNs
            )
        }
    }

    private func resetAudioFrameAccumulators() {
        for source in AudioSource.allCases {
            frameAccumulators[source]?.reset()
        }
    }

    private func resolveHostTimeNs(from hostTime: UInt64) -> UInt64 {
        guard hostTime != 0 else { return DispatchTime.now().uptimeNanoseconds }
        return UInt64(AVAudioTime.seconds(forHostTime: hostTime) * 1_000_000_000)
    }

    private func resolveHostTimeNs(from audioTime: AVAudioTime) -> UInt64 {
        resolveHostTimeNs(from: audioTime.hostTime)
    }

    private func handleLocalASREvent(_ event: LocalASREvent) {
        switch event.type {
        case "ready":
            if let engine = event.engine {
                print("🧠 Local ASR ready: \(engine)")
            }
        case "transcript":
            guard
                let sourceRaw = event.source,
                let source = AudioSource(rawValue: sourceRaw),
                let text = event.text
            else {
                return
            }

            if event.isFinal == true {
                applyFinalTranscript(text, source: source)
            } else {
                applyInterimTranscript(text, source: source)
            }
        case "error":
            handleLocalASRError(event.message ?? "The local ASR worker reported an unknown error.")
        default:
            break
        }
    }

    private func handleLocalASRError(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if trimmed.contains("Local ASR worker exited unexpectedly") && !isRecording {
            return
        }

        print("❌ Local ASR error: \(trimmed)")
        errorMessage = trimmed

        if isRecording {
            stopRecording()
        }
    }

    private func applyInterimTranscript(_ delta: String, source: AudioSource) {
        currentInterim[source, default: ""] += delta

        var startsNewTurn = false
        var chunkID = UUID()
        var chunkTimestamp = Date()
        if let lastIndex = transcriptChunks.lastIndex(where: { !$0.isFinal && $0.source == source }) {
            startsNewTurn = transcriptChunks[lastIndex].startsNewTurn
            chunkID = transcriptChunks[lastIndex].id
            chunkTimestamp = transcriptChunks[lastIndex].timestamp
            transcriptChunks.remove(at: lastIndex)
        }

        if pendingTurnBreak {
            startsNewTurn = true
            pendingTurnBreak = false
        }

        let chunk = TranscriptChunk(
            id: chunkID,
            timestamp: chunkTimestamp,
            source: source,
            text: currentInterim[source] ?? "",
            isFinal: false,
            startsNewTurn: startsNewTurn,
            recordingSegmentID: currentRecordingSegmentID
        )
        transcriptChunks.append(chunk)
    }

    private func applyFinalTranscript(_ transcript: String, source: AudioSource) {
        var startsNewTurn = false
        var chunkID = UUID()
        var chunkTimestamp = Date()
        transcriptChunks.removeAll { chunk in
            guard !chunk.isFinal && chunk.source == source else {
                return false
            }
            startsNewTurn = startsNewTurn || chunk.startsNewTurn
            chunkID = chunk.id
            chunkTimestamp = chunk.timestamp
            return true
        }

        if pendingTurnBreak {
            startsNewTurn = true
            pendingTurnBreak = false
        }

        let chunk = TranscriptChunk(
            id: chunkID,
            timestamp: chunkTimestamp,
            source: source,
            text: transcript,
            isFinal: true,
            startsNewTurn: startsNewTurn,
            recordingSegmentID: currentRecordingSegmentID
        )
        transcriptChunks.append(chunk)
        currentInterim[source] = ""
    }

    private func handleAudioEngineConfigurationChange() {
        print("🔔 Audio engine configuration changed - restarting mic")
        restartMicrophone()
    }

    private func debugLogAudioPacket(source: AudioSource, frameCount: Int, channelData: UnsafeMutablePointer<Int16>) {
        debugAudioPacketCount[source, default: 0] += 1

        let samples = UnsafeBufferPointer(start: channelData, count: frameCount)
        let peak = samples.reduce(0) { max($0, abs(Int($1))) }
        let now = Date()
        let lastLogAt = debugLastAudioLogAt[source] ?? .distantPast
        let shouldLog = now.timeIntervalSince(lastLogAt) >= 1.0

        guard shouldLog else { return }

        debugLastAudioLogAt[source] = now
        let packetCount = debugAudioPacketCount[source, default: 0]
        print("🔊 Audio packet source=\(source.rawValue) packets=\(packetCount) frames=\(frameCount) peak=\(peak)")
    }
}
