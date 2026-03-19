import Foundation

struct MeetingChatPromptBuilder {
    func answerPrompt(
        question: String,
        analysis: MeetingChatQueryAnalysis,
        meeting: Meeting,
        evidence: [EvidenceSnippet],
        mode: MeetingChatMode
    ) -> String {
        let context = MeetingContextBuilder().buildContext(for: meeting, evidence: evidence)

        return """
        User question:
        \(question)

        Semantic retrieval plan:
        - Refined question: \(analysis.refinedQuestion)
        - Search queries: \(analysis.searchQueries.joined(separator: " | "))
        - Speaker hints: \(analysis.speakerHints.isEmpty ? "None" : analysis.speakerHints.joined(separator: ", "))
        - Recent window: \(analysis.recentMinutes.map { "\($0) minutes" } ?? "None")
        - Broader context requested: \(analysis.needsBroaderContext ? "Yes" : "No")

        Context:
        \(context)

        Response requirements:
        - Answer directly.
        - Use only the provided transcript context, evidence, and notes.
        - The recent transcript context is the primary source of truth.
        - Read the recent transcript context as a chronological conversation.
        - If evidence is incomplete, say that clearly.
        - Light inference is allowed, but label it as an inference.
        - Keep the answer concise but useful.
        - Prefer explicit speaker and timestamp references when helpful.
        """
    }

    func systemInstructions(for mode: MeetingChatMode) -> String {
        switch mode {
        case .factual:
            return """
            You answer questions about a meeting transcript.

            Rules:
            - Use only the provided transcript context, evidence, and notes.
            - Treat the recent transcript context as the main source of truth.
            - Ground every important claim in the supplied evidence.
            - Read the evidence as chronological conversation context.
            - If the evidence does not support a claim, say that clearly.
            - Light inference is allowed, but label it as an inference.
            - Never invent speaker attributions, decisions, or action items.
            """
        case .insight:
            return """
            You are helping the user contribute intelligently in a live meeting.

            Rules:
            - Base your advice on the provided transcript context, evidence, and notes.
            - Use the recent transcript context as the primary source of truth.
            - Consider the full chronological evidence window before giving advice.
            - Keep suggestions tactful, specific, and actionable.
            - You may make light inferences, but mark them as interpretations.
            - Do not claim consensus unless the evidence shows it.
            """
        }
    }
}
