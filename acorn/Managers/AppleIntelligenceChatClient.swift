import Foundation
import FoundationModels

enum AppleIntelligenceChatError: LocalizedError {
    case unsupportedOS
    case unavailable(String)
    case contextWindowExceeded

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "Live meeting chat requires macOS 26 or later."
        case .unavailable(let reason):
            return reason
        case .contextWindowExceeded:
            return "That question used too much transcript context for Apple Intelligence. Try again after the app trims more of the older transcript."
        }
    }
}

@available(macOS 26.0, *)
@Generable
private struct MeetingQueryAnalysisPayload {
    var refinedQuestion: String
    var searchQueries: [String]
    var speakerHints: [String]
    var recentMinutes: Int?
    var needsBroaderContext: Bool
}

struct AppleIntelligenceChatClient {
    static let shared = AppleIntelligenceChatClient()

    func availability() -> MeetingChatAvailability {
        guard #available(macOS 26.0, *) else {
            return .unavailable("Live meeting chat requires macOS 26 or later.")
        }

        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailable("Apple Intelligence is not available on this Mac.")
            case .appleIntelligenceNotEnabled:
                return .unavailable("Enable Apple Intelligence in System Settings to use live meeting chat.")
            case .modelNotReady:
                return .unavailable("Apple Intelligence is still preparing its on-device model. Try again in a moment.")
            @unknown default:
                return .unavailable("Apple Intelligence is unavailable right now.")
            }
        }
    }

    func analyzeQuery(
        question: String,
        meeting: Meeting,
        mode: MeetingChatMode
    ) async throws -> MeetingChatQueryAnalysis {
        guard #available(macOS 26.0, *) else {
            throw AppleIntelligenceChatError.unsupportedOS
        }

        try ensureAvailable()

        let session = LanguageModelSession(model: .default) {
            """
            You convert live meeting questions into semantic retrieval instructions.

            Rules:
            - Rewrite the user question into 2 to 4 semantically diverse search queries.
            - Include speaker hints only when the question names or strongly implies a speaker.
            - Set recentMinutes only when the question clearly targets recent time windows.
            - Set needsBroaderContext to true for questions that depend on a back-and-forth exchange, summary, decision, or coaching.
            - Keep all fields grounded in the question itself.
            """
        }

        let participants = [
            meeting.micSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines),
            meeting.systemSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
        ].filter { !$0.isEmpty }

        let response = try await session.respond(
            generating: MeetingQueryAnalysisPayload.self,
            includeSchemaInPrompt: true
        ) {
            """
            Question: \(question)
            Mode: \(mode.rawValue)
            Participants: \(participants.joined(separator: ", "))
            """
        }

        return MeetingChatQueryAnalysis(
            refinedQuestion: response.content.refinedQuestion.trimmingCharacters(in: .whitespacesAndNewlines),
            searchQueries: response.content.searchQueries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            speakerHints: response.content.speakerHints.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            recentMinutes: response.content.recentMinutes,
            needsBroaderContext: response.content.needsBroaderContext
        )
    }

    func answerStream(
        question: String,
        analysis: MeetingChatQueryAnalysis,
        meeting: Meeting,
        evidence: [EvidenceSnippet],
        mode: MeetingChatMode
    ) throws -> AsyncThrowingStream<String, Error> {
        guard #available(macOS 26.0, *) else {
            throw AppleIntelligenceChatError.unsupportedOS
        }

        try ensureAvailable()
        let promptBuilder = MeetingChatPromptBuilder()
        let session = LanguageModelSession(model: .default) {
            promptBuilder.systemInstructions(for: mode)
        }
        let prompt = promptBuilder.answerPrompt(
            question: question,
            analysis: analysis,
            meeting: meeting,
            evidence: evidence,
            mode: mode
        )

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let stream = session.streamResponse(to: prompt)
                    var lastContent = ""
                    for try await snapshot in stream {
                        let content = snapshot.content
                        guard content.count >= lastContent.count else { continue }
                        let newText = String(content.dropFirst(lastContent.count))
                        lastContent = content
                        if !newText.isEmpty {
                            continuation.yield(newText)
                        }
                    }
                    continuation.finish()
                } catch {
                    if isContextWindowError(error) {
                        continuation.finish(throwing: AppleIntelligenceChatError.contextWindowExceeded)
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func ensureAvailable() throws {
        switch availability() {
        case .available:
            return
        case .unavailable(let message):
            throw AppleIntelligenceChatError.unavailable(message)
        }
    }

    private func isContextWindowError(_ error: Error) -> Bool {
        let description = String(describing: error).lowercased()
        let localizedDescription = error.localizedDescription.lowercased()
        return description.contains("exceededcontextwindowsize")
            || description.contains("context window")
            || localizedDescription.contains("context window")
    }
}
