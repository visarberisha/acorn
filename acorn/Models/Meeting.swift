import Foundation

enum AudioSource: String, Codable, CaseIterable {
    case mic = "MIC"
    case system = "SYS"
    
    var displayName: String {
        switch self {
        case .mic:
            return "Me"
        case .system:
            return "Them"
        }
    }
    
    var copyPrefix: String {
        switch self {
        case .mic:
            return "You"
        case .system:
            return "Them"
        }
    }
    
    var icon: String {
        switch self {
        case .mic:
            return "mic.fill"
        case .system:
            return "speaker.wave.2.fill"
        }
    }
}

enum RecordingKind: String, Codable, CaseIterable {
    case meeting
    case note

    var displayName: String {
        switch self {
        case .meeting:
            return "Meeting"
        case .note:
            return "Note"
        }
    }
}

struct TranscriptChunk: Codable, Identifiable, Hashable {
    let id: UUID
    let timestamp: Date
    let source: AudioSource
    let text: String
    let isFinal: Bool
    let startsNewTurn: Bool
    let recordingSegmentID: UUID?

    private enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case source
        case text
        case isFinal
        case startsNewTurn
        case recordingSegmentID
    }
    
    init(id: UUID = UUID(), timestamp: Date = Date(), source: AudioSource, text: String, isFinal: Bool = false, startsNewTurn: Bool = false, recordingSegmentID: UUID? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.text = text
        self.isFinal = isFinal
        self.startsNewTurn = startsNewTurn
        self.recordingSegmentID = recordingSegmentID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        source = try container.decode(AudioSource.self, forKey: .source)
        text = try container.decode(String.self, forKey: .text)
        isFinal = try container.decode(Bool.self, forKey: .isFinal)
        startsNewTurn = try container.decodeIfPresent(Bool.self, forKey: .startsNewTurn) ?? false
        recordingSegmentID = try container.decodeIfPresent(UUID.self, forKey: .recordingSegmentID)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(timestamp, forKey: .timestamp)
        try container.encode(source, forKey: .source)
        try container.encode(text, forKey: .text)
        try container.encode(isFinal, forKey: .isFinal)
        try container.encode(startsNewTurn, forKey: .startsNewTurn)
        try container.encodeIfPresent(recordingSegmentID, forKey: .recordingSegmentID)
    }
}

struct CollapsedTranscriptChunk: Identifiable, Hashable {
    let id: UUID
    let startTimestamp: Date
    let endTimestamp: Date
    let source: AudioSource
    let combinedText: String
    let sourceChunkIDs: [UUID]
    
    init(
        id: UUID = UUID(),
        startTimestamp: Date,
        endTimestamp: Date,
        source: AudioSource,
        combinedText: String,
        sourceChunkIDs: [UUID] = []
    ) {
        self.id = id
        self.startTimestamp = startTimestamp
        self.endTimestamp = endTimestamp
        self.source = source
        self.combinedText = combinedText
        self.sourceChunkIDs = sourceChunkIDs
    }
}

struct Meeting: Codable, Identifiable, Hashable {
    private static let turnBreakThreshold: TimeInterval = 2.5

    let id: UUID
    let date: Date
    var title: String
    var recordingKind: RecordingKind
    var micSpeakerName: String
    var systemSpeakerName: String
    var transcriptChunks: [TranscriptChunk]
    var userNotes: String
    var generatedNotes: String
    var templateId: UUID?  // Add property to track per-meeting template
    var transcriptFileName: String?
    var transcriptIndexSummary: String
    var transcriptIndexSummaryHash: String
    // MARK: - Data versioning
    /// Version of this Meeting record on disk. Useful for migration.
    var dataVersion: Int
    /// Current app data version. Increment whenever you make a breaking change to `Meeting` that requires migration.
    static let currentDataVersion = 4
    
    init(id: UUID = UUID(),
         date: Date = Date(),
         title: String = "",
         recordingKind: RecordingKind = .meeting,
         micSpeakerName: String = "You",
         systemSpeakerName: String = "Them",
         transcriptChunks: [TranscriptChunk] = [],
         userNotes: String = "",
         generatedNotes: String = "",
         templateId: UUID? = nil,
         transcriptFileName: String? = nil,
         transcriptIndexSummary: String = "",
         transcriptIndexSummaryHash: String = "",
         dataVersion: Int = Meeting.currentDataVersion) {
        self.id = id
        self.date = date
        self.title = title
        self.recordingKind = recordingKind
        self.micSpeakerName = micSpeakerName
        self.systemSpeakerName = systemSpeakerName
        self.transcriptChunks = transcriptChunks
        self.userNotes = userNotes
        self.generatedNotes = generatedNotes
        self.templateId = templateId
        self.transcriptFileName = transcriptFileName
        self.transcriptIndexSummary = transcriptIndexSummary
        self.transcriptIndexSummaryHash = transcriptIndexSummaryHash
        self.dataVersion = dataVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case date
        case title
        case recordingKind
        case micSpeakerName
        case systemSpeakerName
        case transcriptChunks
        case userNotes
        case generatedNotes
        case templateId
        case transcriptFileName
        case transcriptIndexSummary
        case transcriptIndexSummaryHash
        case dataVersion
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        date = try container.decode(Date.self, forKey: .date)
        title = try container.decode(String.self, forKey: .title)
        recordingKind = try container.decodeIfPresent(RecordingKind.self, forKey: .recordingKind) ?? .meeting
        micSpeakerName = try container.decodeIfPresent(String.self, forKey: .micSpeakerName) ?? "You"
        systemSpeakerName = try container.decodeIfPresent(String.self, forKey: .systemSpeakerName) ?? "Them"
        transcriptChunks = try container.decodeIfPresent([TranscriptChunk].self, forKey: .transcriptChunks) ?? []
        userNotes = try container.decodeIfPresent(String.self, forKey: .userNotes) ?? ""
        generatedNotes = try container.decodeIfPresent(String.self, forKey: .generatedNotes) ?? ""
        templateId = try container.decodeIfPresent(UUID.self, forKey: .templateId)
        transcriptFileName = try container.decodeIfPresent(String.self, forKey: .transcriptFileName)
        transcriptIndexSummary = try container.decodeIfPresent(String.self, forKey: .transcriptIndexSummary) ?? ""
        transcriptIndexSummaryHash = try container.decodeIfPresent(String.self, forKey: .transcriptIndexSummaryHash) ?? ""
        dataVersion = try container.decodeIfPresent(Int.self, forKey: .dataVersion) ?? 1
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(date, forKey: .date)
        try container.encode(title, forKey: .title)
        try container.encode(recordingKind, forKey: .recordingKind)
        try container.encode(micSpeakerName, forKey: .micSpeakerName)
        try container.encode(systemSpeakerName, forKey: .systemSpeakerName)
        try container.encode(transcriptChunks, forKey: .transcriptChunks)
        try container.encode(userNotes, forKey: .userNotes)
        try container.encode(generatedNotes, forKey: .generatedNotes)
        try container.encodeIfPresent(templateId, forKey: .templateId)
        try container.encodeIfPresent(transcriptFileName, forKey: .transcriptFileName)
        try container.encode(transcriptIndexSummary, forKey: .transcriptIndexSummary)
        try container.encode(transcriptIndexSummaryHash, forKey: .transcriptIndexSummaryHash)
        try container.encode(dataVersion, forKey: .dataVersion)
    }
    
    // Computed property for backward compatibility with existing code
    var transcript: String {
        return transcriptChunks
            .filter { $0.isFinal }
            .map { "[\($0.source.rawValue)] \($0.text)" }
            .joined(separator: " ")
    }
    
    // Formatted transcript for copying with collapsed sequential chunks
    var formattedTranscript: String {
        let finalChunks = transcriptChunks.filter { $0.isFinal }
        return formattedTranscript(from: finalChunks)
    }

    var liveFormattedTranscript: String {
        formattedTranscript(from: transcriptChunks)
    }

    var timestampedLiveFormattedTranscript: String {
        formattedTranscript(from: transcriptChunks, includeTimestamps: true)
    }

    func speakerName(for source: AudioSource) -> String {
        let rawName = source == .mic ? micSpeakerName : systemSpeakerName
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return source.copyPrefix
        }
        return trimmed
    }

    private func formattedTranscript(from chunks: [TranscriptChunk], includeTimestamps: Bool = false) -> String {
        let filteredChunks = chunks.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        
        guard !filteredChunks.isEmpty else { return "" }
        
        var result: [String] = []
        var currentSource: AudioSource?
        var currentTexts: [String] = []
        var currentStartTimestamp: Date?
        var currentEndTimestamp: Date?
        var currentRecordingSegmentID: UUID?
        var previousChunk: TranscriptChunk?
        
        for chunk in filteredChunks {
            if shouldStartNewTurn(for: chunk, previousChunk: previousChunk, currentSource: currentSource, currentRecordingSegmentID: currentRecordingSegmentID) {
                // Finish previous section if exists
                if let source = currentSource, !currentTexts.isEmpty {
                    let combinedText = currentTexts.joined(separator: " ")
                    result.append(formattedLine(source: source,
                                                text: combinedText,
                                                startTimestamp: currentStartTimestamp,
                                                endTimestamp: currentEndTimestamp,
                                                includeTimestamps: includeTimestamps))
                }
                
                // Start new section
                currentSource = chunk.source
                currentTexts = [chunk.text]
                currentStartTimestamp = chunk.timestamp
                currentEndTimestamp = chunk.timestamp
                currentRecordingSegmentID = chunk.recordingSegmentID
            } else {
                // Same source, add to current section
                currentTexts.append(chunk.text)
                currentEndTimestamp = chunk.timestamp
            }

            previousChunk = chunk
        }
        
        // Finish last section
        if let source = currentSource, !currentTexts.isEmpty {
            let combinedText = currentTexts.joined(separator: " ")
            result.append(formattedLine(source: source,
                                        text: combinedText,
                                        startTimestamp: currentStartTimestamp,
                                        endTimestamp: currentEndTimestamp,
                                        includeTimestamps: includeTimestamps))
        }
        
        return result.joined(separator: "  \n")
    }

    private func formattedLine(source: AudioSource, text: String, startTimestamp: Date?, endTimestamp: Date?, includeTimestamps: Bool) -> String {
        let speaker = speakerName(for: source)
        guard includeTimestamps, let startTimestamp else {
            return "\(speaker): \(text)"
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let resolvedEndTimestamp = endTimestamp ?? startTimestamp
        return "[\(formatter.string(from: startTimestamp))-\(formatter.string(from: resolvedEndTimestamp))] \(speaker): \(text)"
    }
    
    // Collapsed chunks for UI display
    var collapsedTranscriptChunks: [CollapsedTranscriptChunk] {
        collapsedTranscriptChunks(from: transcriptChunks)
    }

    var collapsedFinalTranscriptChunks: [CollapsedTranscriptChunk] {
        collapsedTranscriptChunks(from: transcriptChunks.filter(\.isFinal))
    }

    func buildCollapsedTranscriptChunks(includePartialTranscript: Bool = true) -> [CollapsedTranscriptChunk] {
        let chunks = includePartialTranscript ? transcriptChunks : transcriptChunks.filter(\.isFinal)
        return collapsedTranscriptChunks(from: chunks)
    }

    private func collapsedTranscriptChunks(from chunks: [TranscriptChunk]) -> [CollapsedTranscriptChunk] {
        let filteredChunks = chunks.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !filteredChunks.isEmpty else { return [] }

        var collapsed: [CollapsedTranscriptChunk] = []
        var currentSource: AudioSource?
        var currentTexts: [String] = []
        var currentStartTimestamp: Date?
        var currentEndTimestamp: Date?
        var currentID: UUID?
        var currentRecordingSegmentID: UUID?
        var currentChunkIDs: [UUID] = []
        var previousChunk: TranscriptChunk?

        for chunk in filteredChunks {
            if shouldStartNewTurn(for: chunk, previousChunk: previousChunk, currentSource: currentSource, currentRecordingSegmentID: currentRecordingSegmentID) {
                if let source = currentSource,
                   let startTimestamp = currentStartTimestamp,
                   let endTimestamp = currentEndTimestamp,
                   let id = currentID,
                   !currentTexts.isEmpty {
                    collapsed.append(
                        CollapsedTranscriptChunk(
                            id: id,
                            startTimestamp: startTimestamp,
                            endTimestamp: endTimestamp,
                            source: source,
                            combinedText: currentTexts.joined(separator: " "),
                            sourceChunkIDs: currentChunkIDs
                        )
                    )
                }

                currentSource = chunk.source
                currentTexts = [chunk.text]
                currentStartTimestamp = chunk.timestamp
                currentEndTimestamp = chunk.timestamp
                currentID = chunk.id
                currentRecordingSegmentID = chunk.recordingSegmentID
                currentChunkIDs = [chunk.id]
            } else {
                currentTexts.append(chunk.text)
                currentEndTimestamp = chunk.timestamp
                currentChunkIDs.append(chunk.id)
            }

            previousChunk = chunk
        }

        if let source = currentSource,
           let startTimestamp = currentStartTimestamp,
           let endTimestamp = currentEndTimestamp,
           let id = currentID,
           !currentTexts.isEmpty {
            collapsed.append(
                CollapsedTranscriptChunk(
                    id: id,
                    startTimestamp: startTimestamp,
                    endTimestamp: endTimestamp,
                    source: source,
                    combinedText: currentTexts.joined(separator: " "),
                    sourceChunkIDs: currentChunkIDs
                )
            )
        }

        return collapsed
    }

    private func shouldStartNewTurn(
        for chunk: TranscriptChunk,
        previousChunk: TranscriptChunk?,
        currentSource: AudioSource?,
        currentRecordingSegmentID: UUID?
    ) -> Bool {
        guard let currentSource else { return true }
        if chunk.source != currentSource || chunk.startsNewTurn || chunk.recordingSegmentID != currentRecordingSegmentID {
            return true
        }

        guard let previousChunk else { return false }
        return chunk.timestamp.timeIntervalSince(previousChunk.timestamp) >= Meeting.turnBreakThreshold
    }
    
    // Separate computed properties for mic and system transcripts
    var micTranscript: String {
        return transcriptChunks
            .filter { $0.source == .mic && $0.isFinal }
            .map { $0.text }
            .joined(separator: " ")
    }
    
    var systemTranscript: String {
        return transcriptChunks
            .filter { $0.source == .system && $0.isFinal }
            .map { $0.text }
            .joined(separator: " ")
    }
}
