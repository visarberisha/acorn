import Foundation

struct MeetingContextBuilder {
    private let approximateCharactersPerToken = 4
    private let transcriptTailTokenLimit = 2_200
    private let transcriptSnippetCharacterLimit = 400
    private let notesSnippetCharacterLimit = 500

    func buildContext(for meeting: Meeting, evidence: [EvidenceSnippet]) -> String {
        let title = meeting.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Untitled \(meeting.recordingKind.displayName)"
            : meeting.title

        var sections: [String] = [
            "Meeting Title: \(title)",
            "Meeting Type: \(meeting.recordingKind.displayName)",
            "Participants: \(meeting.micSpeakerName) and \(meeting.systemSpeakerName)"
        ]

        let transcriptOverview = meeting.transcriptIndexSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !transcriptOverview.isEmpty {
            sections.append("Transcript Overview: \(transcriptOverview)")
        }

        let transcriptTail = buildTranscriptTail(for: meeting)
        if !transcriptTail.isEmpty {
            sections.append("Recent Transcript Context:")
            sections.append(transcriptTail)
        }

        if transcriptTail.isEmpty && !evidence.isEmpty {
            sections.append("Evidence:")
            let sortedEvidence = evidence.sorted { lhs, rhs in
                if lhs.sourceType == .transcript && rhs.sourceType == .transcript {
                    return (lhs.startTimestamp ?? .distantPast) < (rhs.startTimestamp ?? .distantPast)
                }
                if lhs.sourceType != rhs.sourceType {
                    return lhs.sourceType == .transcript
                }
                return lhs.score > rhs.score
            }

            for (index, snippet) in sortedEvidence.enumerated() {
                sections.append(renderSnippet(snippet, index: index + 1))
            }
        }

        return sections.joined(separator: "\n\n")
    }

    private func buildTranscriptTail(for meeting: Meeting) -> String {
        let turns = meeting.collapsedTranscriptChunks
        guard !turns.isEmpty else { return "" }

        let characterBudget = transcriptTailTokenLimit * approximateCharactersPerToken
        var selectedLines: [String] = []
        var consumedCharacters = 0

        for turn in turns.reversed() {
            let line = renderTranscriptTurn(turn, in: meeting)
            let lineCost = line.count + 1

            if !selectedLines.isEmpty && consumedCharacters + lineCost > characterBudget {
                break
            }

            selectedLines.append(line)
            consumedCharacters += lineCost

            if consumedCharacters >= characterBudget {
                break
            }
        }

        return selectedLines.reversed().joined(separator: "\n")
    }

    private func renderTranscriptTurn(_ turn: CollapsedTranscriptChunk, in meeting: Meeting) -> String {
        let speaker = meeting.speakerName(for: turn.source)
        return "[\(timestamp(from: turn.startTimestamp))-\(timestamp(from: turn.endTimestamp))] \(speaker): \(turn.combinedText)"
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
