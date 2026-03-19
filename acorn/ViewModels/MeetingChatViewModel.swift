import Combine
import Foundation

@MainActor
final class MeetingChatViewModel: ObservableObject {
    private static let firstTokenTimeoutNanoseconds: UInt64 = 45_000_000_000

    @Published var messages: [ChatMessage] = []
    @Published var inputText = ""
    @Published var isGenerating = false
    @Published var errorMessage: String?
    @Published var isPresented = false
    @Published var availability = AppleIntelligenceChatClient.shared.availability()
    @Published var suggestedPrompts: [String] = [
        "What decisions have we made so far?",
        "Who mentioned pricing?",
        "Summarize the last 5 minutes.",
        "What action items have come up?",
        "Tell me something smart I can interject with."
    ]

    private let retrievalService = MeetingRetrievalService.shared
    private let appleClient = AppleIntelligenceChatClient.shared
    private let meetingProvider: () -> Meeting
    private var currentAssistantMessageID: UUID?
    private var generationTask: Task<Void, Never>?

    init(meetingProvider: @escaping () -> Meeting) {
        self.meetingProvider = meetingProvider
    }

    func refreshAvailability() {
        availability = appleClient.availability()
    }

    func submitCurrentInput() {
        let prompt = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        inputText = ""
        submit(prompt)
    }

    func submit(_ prompt: String) {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return }

        refreshAvailability()
        if case .unavailable(let message) = availability {
            errorMessage = message
            return
        }

        cancel()

        let mode = classify(prompt: trimmedPrompt)
        let meeting = meetingProvider()

        let userMessage = ChatMessage(role: .user, content: trimmedPrompt, mode: mode)
        messages.append(userMessage)

        let assistantMessageID = UUID()
        currentAssistantMessageID = assistantMessageID
        messages.append(
            ChatMessage(
                id: assistantMessageID,
                role: .assistant,
                content: "",
                citations: [],
                mode: mode
            )
        )

        isGenerating = true
        errorMessage = nil

        generationTask = Task {
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: Self.firstTokenTimeoutNanoseconds)
                guard !Task.isCancelled else { return }
                await self?.handleGenerationTimeout(for: assistantMessageID)
            }

            do {
                let analysis = try await appleClient.analyzeQuery(
                    question: trimmedPrompt,
                    meeting: meeting,
                    mode: mode
                )

                let evidence = retrievalService.retrieveEvidence(
                    for: trimmedPrompt,
                    analysis: analysis,
                    meeting: meeting,
                    includePartialTranscript: UserDefaultsManager.shared.meetingChatIncludePartialTranscript
                )

                applyCitations(from: evidence, to: assistantMessageID)

                let stream = try appleClient.answerStream(
                    question: trimmedPrompt,
                    analysis: analysis,
                    meeting: meeting,
                    evidence: evidence,
                    mode: mode
                )

                for try await chunk in stream {
                    timeoutTask.cancel()
                    guard assistantMessageID == self.currentAssistantMessageID else { break }
                    appendChunk(chunk, to: assistantMessageID)
                }

                timeoutTask.cancel()
                finalizeAssistantMessage(id: assistantMessageID)
            } catch {
                timeoutTask.cancel()
                if !isCancellationError(error) {
                    errorMessage = error.localizedDescription
                    if let index = messages.firstIndex(where: { $0.id == assistantMessageID }),
                       messages[index].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        messages.remove(at: index)
                    }
                }
                currentAssistantMessageID = nil
                isGenerating = false
            }
        }
    }

    func cancel() {
        generationTask?.cancel()
        generationTask = nil
        currentAssistantMessageID = nil
        isGenerating = false
    }

    private func appendChunk(_ chunk: String, to messageID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages[index].content += chunk
    }

    private func applyCitations(from evidence: [EvidenceSnippet], to messageID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages[index].citations = evidence.prefix(3).map { snippet in
            ChatCitation(
                id: UUID(),
                transcriptTurnID: snippet.transcriptTurnID,
                speaker: snippet.speaker,
                startTimestamp: snippet.startTimestamp,
                endTimestamp: snippet.endTimestamp,
                preview: snippet.text
            )
        }
    }

    private func finalizeAssistantMessage(id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else {
            isGenerating = false
            return
        }

        if messages[index].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages[index].content = "I couldn't find enough grounded evidence yet to answer that."
        }

        currentAssistantMessageID = nil
        generationTask = nil
        isGenerating = false
    }

    private func handleGenerationTimeout(for messageID: UUID) {
        guard currentAssistantMessageID == messageID else { return }
        generationTask?.cancel()
        errorMessage = "Apple Intelligence took too long to begin answering. Try again, or ask a shorter question."
        if let index = messages.firstIndex(where: { $0.id == messageID }),
           messages[index].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.remove(at: index)
        }
        currentAssistantMessageID = nil
        generationTask = nil
        isGenerating = false
    }

    private func classify(prompt: String) -> MeetingChatMode {
        let lowercased = prompt.lowercased()
        let insightHints = [
            "interject",
            "push back",
            "smart",
            "suggest",
            "should i say",
            "how should i respond"
        ]
        return insightHints.contains(where: { lowercased.contains($0) }) ? .insight : .factual
    }

    private func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return true
        }

        return false
    }
}
