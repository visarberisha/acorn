import Foundation

struct MeetingChatPromptBuilder {
    func buildMessages(
        question: String,
        meeting: Meeting,
        evidence: [EvidenceSnippet],
        mode: MeetingChatMode
    ) -> [LocalLLMMessage] {
        let systemPrompt = systemPrompt(for: mode)
        let context = MeetingContextBuilder().buildContext(for: meeting, evidence: evidence)
        let userPrompt = """
        User question:
        \(question)

        Context:
        \(context)

        Response requirements:
        - Answer directly.
        - Stay grounded in the provided context.
        - If evidence is incomplete, say so.
        - Keep the answer concise but useful.
        """

        return [
            LocalLLMMessage(role: .system, content: systemPrompt),
            LocalLLMMessage(role: .user, content: userPrompt)
        ]
    }

    private func systemPrompt(for mode: MeetingChatMode) -> String {
        switch mode {
        case .factual:
            return """
            You answer questions about a meeting transcript.

            Rules:
            - Use only the provided transcript evidence and notes.
            - Ground every important claim in the supplied evidence.
            - If the evidence does not support a claim, say that clearly.
            - Light inference is allowed, but label it as an inference.
            - Never invent speaker attributions, decisions, or action items.
            """
        case .insight:
            return """
            You are helping the user contribute intelligently in a live meeting.

            Rules:
            - Base your advice on the provided transcript evidence and notes.
            - Keep suggestions tactful, specific, and actionable.
            - You may make light inferences, but mark them as interpretations.
            - Do not claim consensus unless the evidence shows it.
            """
        }
    }
}
