import Foundation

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

enum MeetingChatAvailability: Equatable {
    case available
    case unavailable(String)
}

struct MeetingChatQueryAnalysis: Hashable, Codable {
    let refinedQuestion: String
    let searchQueries: [String]
    let speakerHints: [String]
    let recentMinutes: Int?
    let needsBroaderContext: Bool

    static func fallback(for question: String, meeting: Meeting) -> MeetingChatQueryAnalysis {
        let normalizedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercasedQuestion = normalizedQuestion.lowercased()
        let speakerHints = [
            meeting.micSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines),
            meeting.systemSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines),
            AudioSource.mic.copyPrefix,
            AudioSource.system.copyPrefix
        ].filter { candidate in
            let normalizedCandidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !normalizedCandidate.isEmpty && lowercasedQuestion.contains(normalizedCandidate)
        }

        return MeetingChatQueryAnalysis(
            refinedQuestion: normalizedQuestion,
            searchQueries: [normalizedQuestion],
            speakerHints: speakerHints,
            recentMinutes: nil,
            needsBroaderContext: false
        )
    }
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
