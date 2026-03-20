import Foundation

enum LocalLLMQualityPreset: String, CaseIterable, Codable {
    case balanced = "Balanced"
    case highQuality = "High Quality"
    case lowMemory = "Low Memory"

    var contextLength: Int {
        switch self {
        case .balanced:
            return 32768
        case .highQuality:
            return 65536
        case .lowMemory:
            return 16384
        }
    }

    var maxOutputTokens: Int {
        switch self {
        case .balanced:
            return 700
        case .highQuality:
            return 900
        case .lowMemory:
            return 500
        }
    }
}

enum MeetingChatMode: String, Codable {
    case factual
    case insight
}

enum EvidenceSourceType: String, Codable {
    case transcript
    case userNotes
}

enum ChatRole: String, Codable {
    case system
    case user
    case assistant
}

struct LocalLLMConfiguration: Equatable {
    let binaryPath: String
    let modelPath: String
    let qualityPreset: LocalLLMQualityPreset

    var contextLength: Int {
        qualityPreset.contextLength
    }
}

struct LocalLLMMessage: Codable, Hashable {
    let role: ChatRole
    let content: String
}

struct LocalLLMGenerationRequest: Hashable {
    let messages: [LocalLLMMessage]
    let temperature: Double
    let maxTokens: Int
}

struct EvidenceSnippet: Identifiable, Hashable, Codable {
    let id: UUID
    let meetingID: UUID
    let sourceType: EvidenceSourceType
    let transcriptTurnID: UUID?
    let sourceChunkIDs: [UUID]
    let speaker: String?
    let startTimestamp: Date?
    let endTimestamp: Date?
    let text: String
    let score: Double
}

struct ChatCitation: Identifiable, Hashable, Codable {
    let id: UUID
    let transcriptTurnID: UUID?
    let speaker: String?
    let startTimestamp: Date?
    let endTimestamp: Date?
    let preview: String
}

struct ChatMessage: Identifiable, Hashable, Codable {
    let id: UUID
    let role: ChatRole
    var content: String
    var citations: [ChatCitation]
    let createdAt: Date
    let mode: MeetingChatMode

    init(
        id: UUID = UUID(),
        role: ChatRole,
        content: String,
        citations: [ChatCitation] = [],
        createdAt: Date = Date(),
        mode: MeetingChatMode
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.citations = citations
        self.createdAt = createdAt
        self.mode = mode
    }
}
