import Foundation

struct MeetingContextBuilder {
    private let transcriptSnippetCharacterLimit = 500
    private let notesSnippetCharacterLimit = 800

    func buildContext(for meeting: Meeting, evidence: [EvidenceSnippet]) -> String {
        let title = meeting.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Untitled \(meeting.recordingKind.displayName)"
            : meeting.title

        var sections: [String] = [
            "Meeting Title: \(title)",
            "Meeting Type: \(meeting.recordingKind.displayName)",
            "Participants: \(meeting.micSpeakerName) and \(meeting.systemSpeakerName)"
        ]

        if !evidence.isEmpty {
            sections.append("Evidence:")
            for (index, snippet) in evidence.enumerated() {
                sections.append(renderSnippet(snippet, index: index + 1))
            }
        }

        return sections.joined(separator: "\n\n")
    }

    private func renderSnippet(_ snippet: EvidenceSnippet, index: Int) -> String {
        var lines = ["[Snippet \(index)]"]
        lines.append("Source: \(snippet.sourceType == .transcript ? "Transcript" : "My Notes")")

        if let speaker = snippet.speaker {
            lines.append("Speaker: \(speaker)")
        }

        if let start = snippet.startTimestamp, let end = snippet.endTimestamp {
            lines.append("Time: \(timestamp(from: start))-\(timestamp(from: end))")
        }

        let characterLimit = snippet.sourceType == .transcript
            ? transcriptSnippetCharacterLimit
            : notesSnippetCharacterLimit
        lines.append("Text: \(truncated(snippet.text, limit: characterLimit))")
        return lines.joined(separator: "\n")
    }

    private func timestamp(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    private func truncated(_ text: String, limit: Int) -> String {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count > limit else { return normalized }
        let cutoff = normalized.index(normalized.startIndex, offsetBy: limit)
        return normalized[..<cutoff].trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }
}
