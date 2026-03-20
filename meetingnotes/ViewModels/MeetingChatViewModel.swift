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
    @Published var suggestedPrompts: [String] = [
        "What decisions have we made so far?",
        "Who mentioned pricing?",
        "Summarize the last 5 minutes.",
        "What action items have come up?",
        "Tell me something smart I can interject with."
    ]

    private let retrievalService = MeetingRetrievalService.shared
    private let promptBuilder = MeetingChatPromptBuilder()
    private let llmClient = LocalLLMClient.shared
    private var cancellables = Set<AnyCancellable>()
    private var currentAssistantMessageID: UUID?
    private let meetingProvider: () -> Meeting

    init(meetingProvider: @escaping () -> Meeting) {
        self.meetingProvider = meetingProvider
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

        let mode = classify(prompt: trimmedPrompt)
        let meeting = meetingProvider()
        let evidence = retrievalService.retrieveEvidence(
            for: trimmedPrompt,
            meeting: meeting,
            includePartialTranscript: UserDefaultsManager.shared.localLLMIncludePartialTranscript
        )

        let userMessage = ChatMessage(role: .user, content: trimmedPrompt, mode: mode)
        messages.append(userMessage)

        let assistantMessageID = UUID()
        currentAssistantMessageID = assistantMessageID
        messages.append(
            ChatMessage(
                id: assistantMessageID,
                role: .assistant,
                content: "",
                citations: citations(from: evidence),
                mode: mode
            )
        )

        isGenerating = true
        errorMessage = nil

        let configuration: LocalLLMConfiguration
        do {
            configuration = try LocalLLMRuntimeResolver.resolveConfiguration()
        } catch {
            messages.removeAll { $0.id == assistantMessageID }
            isGenerating = false
            errorMessage = error.localizedDescription
            return
        }

        let request = LocalLLMGenerationRequest(
            messages: promptBuilder.buildMessages(question: trimmedPrompt, meeting: meeting, evidence: evidence, mode: mode),
            temperature: mode == .factual ? 0.15 : 0.45,
            maxTokens: configuration.qualityPreset.maxOutputTokens
        )

        Task {
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: Self.firstTokenTimeoutNanoseconds)
                guard !Task.isCancelled else { return }
                await self?.handleGenerationTimeout(for: assistantMessageID)
            }

            do {
                let stream = llmClient.generate(request: request, configuration: configuration)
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
                isGenerating = false
            }
        }
    }

    func cancel() {
        llmClient.cancelGeneration()
        currentAssistantMessageID = nil
        isGenerating = false
    }

    private func appendChunk(_ chunk: String, to messageID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages[index].content += chunk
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
        isGenerating = false
    }

    private func handleGenerationTimeout(for messageID: UUID) {
        guard currentAssistantMessageID == messageID else { return }
        llmClient.cancelGeneration()
        errorMessage = "The local LLM took too long to begin answering. Try again, or ask a shorter question."
        if let index = messages.firstIndex(where: { $0.id == messageID }),
           messages[index].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.remove(at: index)
        }
        currentAssistantMessageID = nil
        isGenerating = false
    }

    private func citations(from evidence: [EvidenceSnippet]) -> [ChatCitation] {
        evidence.prefix(3).map { snippet in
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

        return nsError.localizedDescription.contains("SwiftCancellationError")
    }
}
