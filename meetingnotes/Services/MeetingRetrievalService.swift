import Foundation

final class MeetingRetrievalService {
    static let shared = MeetingRetrievalService()

    private init() {}

    private struct RankedTurn {
        let index: Int
        let snippet: EvidenceSnippet
    }

    func retrieveEvidence(
        for query: String,
        meeting: Meeting,
        includePartialTranscript: Bool
    ) -> [EvidenceSnippet] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return [] }

        let transcriptTurns = includePartialTranscript ? meeting.collapsedTranscriptChunks : meeting.collapsedFinalTranscriptChunks
        let queryTokens = tokenize(normalizedQuery)
        let latestTimestamp = transcriptTurns.last?.endTimestamp ?? meeting.date
        let recentWindow = recentInterval(from: normalizedQuery)

        let mentionedSpeakers = mentionedSpeakers(in: normalizedQuery, meeting: meeting)
        let rankedTurns: [RankedTurn] = transcriptTurns.enumerated().compactMap { index, turn in
            if let recentWindow {
                let cutoff = latestTimestamp.addingTimeInterval(-recentWindow)
                if turn.endTimestamp < cutoff {
                    return nil
                }
            }

            let text = turn.combinedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }

            let speaker = meeting.speakerName(for: turn.source)
            let score = scoreSnippet(
                query: normalizedQuery,
                queryTokens: queryTokens,
                text: text,
                speaker: speaker,
                mentionedSpeakers: mentionedSpeakers,
                endTimestamp: turn.endTimestamp,
                latestTimestamp: latestTimestamp
            )

            let snippet = EvidenceSnippet(
                id: UUID(),
                meetingID: meeting.id,
                sourceType: .transcript,
                transcriptTurnID: turn.id,
                sourceChunkIDs: turn.sourceChunkIDs,
                speaker: speaker,
                startTimestamp: turn.startTimestamp,
                endTimestamp: turn.endTimestamp,
                text: text,
                score: score
            )
            return RankedTurn(index: index, snippet: snippet)
        }

        var snippets: [EvidenceSnippet] = expandTranscriptContext(from: rankedTurns, transcriptTurns: transcriptTurns)

        let noteText = meeting.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !noteText.isEmpty {
            let noteScore = scoreSnippet(
                query: normalizedQuery,
                queryTokens: queryTokens,
                text: noteText,
                speaker: "My Notes",
                mentionedSpeakers: mentionedSpeakers,
                endTimestamp: latestTimestamp,
                latestTimestamp: latestTimestamp
            )
            snippets.append(
                EvidenceSnippet(
                    id: UUID(),
                    meetingID: meeting.id,
                    sourceType: .userNotes,
                    transcriptTurnID: nil,
                    sourceChunkIDs: [],
                    speaker: "My Notes",
                    startTimestamp: nil,
                    endTimestamp: nil,
                    text: noteText,
                    score: noteScore
                )
            )
        }

        return snippets
            .filter { $0.score > 0 }
            .sorted { lhs, rhs in
                if lhs.score == rhs.score {
                    return (lhs.endTimestamp ?? .distantPast) > (rhs.endTimestamp ?? .distantPast)
                }
                return lhs.score > rhs.score
            }
            .prefix(4)
            .map { $0 }
    }

    private func scoreSnippet(
        query: String,
        queryTokens: [String],
        text: String,
        speaker: String?,
        mentionedSpeakers: Set<String>,
        endTimestamp: Date,
        latestTimestamp: Date
    ) -> Double {
        let normalizedText = text.lowercased()
        var score = 0.0

        for token in queryTokens where normalizedText.contains(token) {
            score += 2.0
        }

        let normalizedSpeaker = speaker?.lowercased() ?? ""
        for token in queryTokens where !normalizedSpeaker.isEmpty && normalizedSpeaker.contains(token) {
            score += 3.0
        }

        if !normalizedSpeaker.isEmpty && mentionedSpeakers.contains(normalizedSpeaker) {
            score += 5.0
        }

        if normalizedText.contains(query.lowercased()) {
            score += 5.0
        }

        if query.lowercased().contains("who said") {
            score += normalizedText.contains("\"") ? 1.5 : 0
            score += normalizedSpeaker.isEmpty ? 0 : 2.0
        }

        if query.lowercased().contains("decision") || query.lowercased().contains("decide") {
            if normalizedText.contains("decide") || normalizedText.contains("decision") || normalizedText.contains("will ") {
                score += 2.5
            }
        }

        if query.lowercased().contains("action") || query.lowercased().contains("follow up") {
            if normalizedText.contains("action") || normalizedText.contains("follow") || normalizedText.contains("todo") {
                score += 2.5
            }
        }

        let age = latestTimestamp.timeIntervalSince(endTimestamp)
        score += max(0, 2.5 - (age / 300))

        return score
    }

    private func expandTranscriptContext(
        from rankedTurns: [RankedTurn],
        transcriptTurns: [CollapsedTranscriptChunk]
    ) -> [EvidenceSnippet] {
        let topTurns = rankedTurns
            .filter { $0.snippet.score > 0 }
            .sorted { lhs, rhs in
                if lhs.snippet.score == rhs.snippet.score {
                    return lhs.index > rhs.index
                }
                return lhs.snippet.score > rhs.snippet.score
            }
            .prefix(3)

        var selectedIndices = Set<Int>()
        for rankedTurn in topTurns {
            selectedIndices.insert(rankedTurn.index)

            if rankedTurn.index > 0 {
                selectedIndices.insert(rankedTurn.index - 1)
            }

            if rankedTurn.index + 1 < transcriptTurns.count {
                selectedIndices.insert(rankedTurn.index + 1)
            }
        }

        return rankedTurns
            .filter { selectedIndices.contains($0.index) }
            .map(\.snippet)
    }

    private func tokenize(_ text: String) -> [String] {
        let separators = CharacterSet.alphanumerics.inverted
        return text
            .lowercased()
            .components(separatedBy: separators)
            .filter { $0.count > 2 }
    }

    private func recentInterval(from query: String) -> TimeInterval? {
        let lowercased = query.lowercased()
        guard let range = lowercased.range(of: #"last\s+(\d+)\s+minutes?"#, options: .regularExpression) else {
            return nil
        }

        let match = String(lowercased[range])
        let digits = match.compactMap(\.wholeNumberValue)
        guard !digits.isEmpty else { return nil }

        let value = digits.reduce(0) { ($0 * 10) + $1 }
        return TimeInterval(value * 60)
    }

    private func mentionedSpeakers(in query: String, meeting: Meeting) -> Set<String> {
        let normalizedQuery = query.lowercased()
        let candidates = [
            meeting.micSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines),
            meeting.systemSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines),
            AudioSource.mic.copyPrefix,
            AudioSource.system.copyPrefix
        ]

        return Set(
            candidates
                .map { $0.lowercased() }
                .filter { !$0.isEmpty && normalizedQuery.contains($0) }
        )
    }
}
