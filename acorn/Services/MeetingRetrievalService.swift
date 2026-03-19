import Foundation
import NaturalLanguage

final class MeetingRetrievalService {
    static let shared = MeetingRetrievalService()

    private let sentenceEmbedding = NLEmbedding.sentenceEmbedding(for: .english)

    private init() {}

    private struct RankedTurn {
        let index: Int
        let snippet: EvidenceSnippet
    }

    func retrieveEvidence(
        for query: String,
        analysis: MeetingChatQueryAnalysis,
        meeting: Meeting,
        includePartialTranscript: Bool
    ) -> [EvidenceSnippet] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return [] }

        let transcriptTurns = includePartialTranscript ? meeting.collapsedTranscriptChunks : meeting.collapsedFinalTranscriptChunks
        let latestTimestamp = transcriptTurns.last?.endTimestamp ?? meeting.date
        let recentMinutes = analysis.recentMinutes ?? recentInterval(from: normalizedQuery)
        let queryVariants = queryVariants(for: normalizedQuery, analysis: analysis)
        let broaderContext = prefersBroaderContext(for: normalizedQuery, analysis: analysis)

        let rankedTurns: [RankedTurn] = transcriptTurns.enumerated().compactMap { index, turn in
            if let recentMinutes {
                let cutoff = latestTimestamp.addingTimeInterval(-TimeInterval(recentMinutes * 60))
                if turn.endTimestamp < cutoff {
                    return nil
                }
            }

            let text = turn.combinedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }

            let speaker = meeting.speakerName(for: turn.source)
            let score = scoreSnippet(
                queryVariants: queryVariants,
                text: text,
                speaker: speaker,
                speakerHints: analysis.speakerHints,
                endTimestamp: turn.endTimestamp,
                latestTimestamp: latestTimestamp,
                prefersBroaderContext: broaderContext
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

        var snippets = expandTranscriptContext(
            from: rankedTurns,
            transcriptTurns: transcriptTurns,
            meeting: meeting,
            broaderContext: broaderContext
        )

        let noteText = meeting.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !noteText.isEmpty {
            let noteScore = scoreSnippet(
                queryVariants: queryVariants,
                text: noteText,
                speaker: "My Notes",
                speakerHints: analysis.speakerHints,
                endTimestamp: latestTimestamp,
                latestTimestamp: latestTimestamp,
                prefersBroaderContext: broaderContext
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
                if lhs.sourceType == .transcript && rhs.sourceType == .transcript {
                    return (lhs.startTimestamp ?? .distantPast) < (rhs.startTimestamp ?? .distantPast)
                }
                if lhs.score == rhs.score {
                    return (lhs.endTimestamp ?? .distantPast) > (rhs.endTimestamp ?? .distantPast)
                }
                return lhs.score > rhs.score
            }
            .prefix(broaderContext ? 7 : 5)
            .map { $0 }
    }

    private func queryVariants(for question: String, analysis: MeetingChatQueryAnalysis) -> [String] {
        var variants = [question, analysis.refinedQuestion]
        variants.append(contentsOf: analysis.searchQueries)
        return Array(Set(variants.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }))
    }

    private func scoreSnippet(
        queryVariants: [String],
        text: String,
        speaker: String?,
        speakerHints: [String],
        endTimestamp: Date,
        latestTimestamp: Date,
        prefersBroaderContext: Bool
    ) -> Double {
        let semanticScore = semanticSimilarityScore(queryVariants: queryVariants, text: text)
        var score = semanticScore * 10.0

        let normalizedSpeaker = speaker?.lowercased() ?? ""
        for speakerHint in speakerHints where !normalizedSpeaker.isEmpty {
            if normalizedSpeaker.contains(speakerHint.lowercased()) {
                score += 3.0
            }
        }

        let lowercasedText = text.lowercased()
        for variant in queryVariants {
            let normalizedVariant = variant.lowercased()
            if lowercasedText.contains(normalizedVariant) {
                score += 1.5
            }
        }

        let age = latestTimestamp.timeIntervalSince(endTimestamp)
        let recencyBoost = max(0, 0.75 - (age / 900))
        score += prefersBroaderContext ? (recencyBoost * 0.5) : recencyBoost

        return score
    }

    private func semanticSimilarityScore(queryVariants: [String], text: String) -> Double {
        guard let sentenceEmbedding else {
            return 0
        }

        return queryVariants.reduce(0.0) { bestScore, query in
            let distance = sentenceEmbedding.distance(between: query, and: text, distanceType: .cosine)
            let similarity = max(0, 1 - (distance / 2))
            return max(bestScore, similarity)
        }
    }

    private func expandTranscriptContext(
        from rankedTurns: [RankedTurn],
        transcriptTurns: [CollapsedTranscriptChunk],
        meeting: Meeting,
        broaderContext: Bool
    ) -> [EvidenceSnippet] {
        let neighborRadius = broaderContext ? 4 : 2
        let topTurns = rankedTurns
            .filter { $0.snippet.score > 0 }
            .sorted { lhs, rhs in
                if lhs.snippet.score == rhs.snippet.score {
                    return lhs.index > rhs.index
                }
                return lhs.snippet.score > rhs.snippet.score
            }
            .prefix(broaderContext ? 5 : 4)

        var selectedIndices = Set<Int>()
        for rankedTurn in topTurns {
            let lowerBound = max(0, rankedTurn.index - neighborRadius)
            let upperBound = min(transcriptTurns.count - 1, rankedTurn.index + neighborRadius)
            for index in lowerBound...upperBound {
                selectedIndices.insert(index)
            }
        }

        let orderedIndices = selectedIndices.sorted()
        guard !orderedIndices.isEmpty else { return [] }

        var groupedRanges: [[Int]] = []
        var currentRange: [Int] = []

        for index in orderedIndices {
            if let last = currentRange.last, index == last + 1 {
                currentRange.append(index)
            } else {
                if !currentRange.isEmpty {
                    groupedRanges.append(currentRange)
                }
                currentRange = [index]
            }
        }

        if !currentRange.isEmpty {
            groupedRanges.append(currentRange)
        }

        let scoreByIndex = Dictionary(uniqueKeysWithValues: rankedTurns.map { ($0.index, $0.snippet.score) })

        return groupedRanges.compactMap { range in
            guard let firstIndex = range.first, let lastIndex = range.last else {
                return nil
            }

            let turns = range.map { transcriptTurns[$0] }
            let combinedText = turns.map { turn in
                "\(meeting.speakerName(for: turn.source)): \(turn.combinedText)"
            }.joined(separator: "\n")

            let combinedChunkIDs = turns.flatMap(\.sourceChunkIDs)
            let bestScore = range.compactMap { scoreByIndex[$0] }.max() ?? 0

            return EvidenceSnippet(
                id: UUID(),
                meetingID: meeting.id,
                sourceType: .transcript,
                transcriptTurnID: transcriptTurns[firstIndex].id,
                sourceChunkIDs: combinedChunkIDs,
                speaker: turns.count == 1 ? meeting.speakerName(for: turns[0].source) : "Multiple speakers",
                startTimestamp: transcriptTurns[firstIndex].startTimestamp,
                endTimestamp: transcriptTurns[lastIndex].endTimestamp,
                text: combinedText,
                score: bestScore
            )
        }
    }

    private func recentInterval(from query: String) -> Int? {
        let lowercased = query.lowercased()
        guard let range = lowercased.range(of: #"last\s+(\d+)\s+minutes?"#, options: .regularExpression) else {
            return nil
        }

        let match = String(lowercased[range])
        let digits = match.compactMap(\.wholeNumberValue)
        guard !digits.isEmpty else { return nil }

        return digits.reduce(0) { ($0 * 10) + $1 }
    }

    private func prefersBroaderContext(for query: String, analysis: MeetingChatQueryAnalysis) -> Bool {
        if analysis.needsBroaderContext {
            return true
        }

        let lowercased = query.lowercased()
        let broaderHints = [
            "what did",
            "what do",
            "feedback",
            "decide",
            "decision",
            "action item",
            "summary",
            "summarize",
            "why",
            "concern",
            "tension",
            "interject",
            "respond",
            "think about",
            "most likely"
        ]

        return broaderHints.contains { lowercased.contains($0) }
    }
}
