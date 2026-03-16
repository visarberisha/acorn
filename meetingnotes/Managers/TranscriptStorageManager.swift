import CryptoKit
import Foundation
import OpenAI

actor TranscriptStorageManager {
    static let shared = TranscriptStorageManager()

    private let claudeHeader = "Transcripts Index: This file is auto-maintained. Claude should read this first to orient itself before searching transcripts."
    private var pendingSyncTasks: [UUID: Task<Void, Never>] = [:]
    private var latestScheduledMeetings: [UUID: Meeting] = [:]
    private var summaryCache: [UUID: (hash: String, summary: String)] = [:]

    private init() {}

    func prepareMeetingForSave(_ meeting: Meeting) -> Meeting {
        var preparedMeeting = meeting
        let hasTranscriptContent = !preparedMeeting.liveFormattedTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if hasTranscriptContent || preparedMeeting.transcriptFileName != nil {
            preparedMeeting.transcriptFileName = resolveFileName(for: preparedMeeting)
        }

        preparedMeeting.dataVersion = Meeting.currentDataVersion
        return preparedMeeting
    }

    func scheduleSync(for meeting: Meeting) {
        latestScheduledMeetings[meeting.id] = meeting
        pendingSyncTasks[meeting.id]?.cancel()
        pendingSyncTasks[meeting.id] = Task {
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard !Task.isCancelled else { return }
            guard let latestMeeting = self.latestScheduledMeetings[meeting.id] else {
                self.pendingSyncTasks[meeting.id] = nil
                return
            }
            await self.syncMeeting(latestMeeting)
        }
    }

    func scheduleDelete(for meeting: Meeting) {
        latestScheduledMeetings.removeValue(forKey: meeting.id)
        pendingSyncTasks[meeting.id]?.cancel()
        pendingSyncTasks[meeting.id] = Task {
            await self.deleteArtifacts(for: meeting)
        }
    }

    func syncNow(for meeting: Meeting) async {
        latestScheduledMeetings[meeting.id] = meeting
        pendingSyncTasks[meeting.id]?.cancel()
        pendingSyncTasks[meeting.id] = nil
        await syncMeeting(meeting)
    }

    private func syncMeeting(_ meeting: Meeting) async {
        defer {
            pendingSyncTasks[meeting.id] = nil
            latestScheduledMeetings[meeting.id] = meeting
        }

        let transcriptText = meeting.liveFormattedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcriptText.isEmpty else {
            return
        }

        guard let fileName = meeting.transcriptFileName ?? buildOptionalFileName(for: meeting) else {
            return
        }

        guard let transcriptsDirectory = CoworkingWorkspaceManager.shared.transcriptsDirectoryURL(),
              CoworkingWorkspaceManager.shared.ensureTranscriptsDirectoryExists() else {
            return
        }

        let markdownURL = transcriptsDirectory.appendingPathComponent(fileName)
        let claudeURL = transcriptsDirectory.appendingPathComponent("CLAUDE.md")

        let markdown = renderMarkdown(for: meeting, fileName: fileName)
        let summaryHash = contentHash(for: meeting)
        let summary = await summaryForMeeting(meeting, summaryHash: summaryHash)
        let indexLine = renderIndexLine(for: meeting, fileName: fileName, summary: summary)

        _ = CoworkingWorkspaceManager.shared.withSecurityScopedAccess(to: transcriptsDirectory.deletingLastPathComponent()) {
            do {
                try removeStaleTranscriptFiles(for: meeting.id, keeping: fileName, in: transcriptsDirectory)
                try writeAtomically(markdown, to: markdownURL)
                try ensureClaudeIndexExists(at: claudeURL)
                try upsertIndexLine(indexLine, for: meeting.id, in: claudeURL)
            } catch {
                print("❌ Failed to sync transcript files for meeting \(meeting.id): \(error)")
            }
        }
    }

    private func deleteArtifacts(for meeting: Meeting) async {
        defer { pendingSyncTasks[meeting.id] = nil }
        summaryCache.removeValue(forKey: meeting.id)

        guard let transcriptsDirectory = CoworkingWorkspaceManager.shared.transcriptsDirectoryURL() else {
            return
        }

        let claudeURL = transcriptsDirectory.appendingPathComponent("CLAUDE.md")

        _ = CoworkingWorkspaceManager.shared.withSecurityScopedAccess(to: transcriptsDirectory.deletingLastPathComponent()) {
            do {
                if let fileName = meeting.transcriptFileName {
                    let markdownURL = transcriptsDirectory.appendingPathComponent(fileName)
                    if FileManager.default.fileExists(atPath: markdownURL.path) {
                        try FileManager.default.removeItem(at: markdownURL)
                    }
                }

                if FileManager.default.fileExists(atPath: claudeURL.path) {
                    try removeIndexLine(for: meeting.id, in: claudeURL)
                }
            } catch {
                print("❌ Failed to delete transcript artifacts for meeting \(meeting.id): \(error)")
            }
        }
    }

    private func summaryForMeeting(_ meeting: Meeting, summaryHash: String) async -> String {
        if let cachedSummary = summaryCache[meeting.id], cachedSummary.hash == summaryHash {
            return cachedSummary.summary
        }

        if meeting.transcriptIndexSummaryHash == summaryHash,
           !meeting.transcriptIndexSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            summaryCache[meeting.id] = (summaryHash, meeting.transcriptIndexSummary)
            return meeting.transcriptIndexSummary
        }

        if let generatedSummary = await generateSummary(for: meeting) {
            summaryCache[meeting.id] = (summaryHash, generatedSummary)
            return generatedSummary
        }

        let fallback = fallbackSummary(for: meeting)
        summaryCache[meeting.id] = (summaryHash, fallback)
        return fallback
    }

    private func generateSummary(for meeting: Meeting) async -> String? {
        guard let apiKey = KeychainHelper.shared.getAPIKey(), !apiKey.isEmpty else {
            return nil
        }

        let transcript = meeting.liveFormattedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else {
            return nil
        }

        let systemMessage = ChatQuery.ChatCompletionMessageParam(
            role: .system,
            content: "Write a single sentence of at most 18 words describing this transcript for a searchable index. Avoid markdown."
        )
        let userMessage = ChatQuery.ChatCompletionMessageParam(
            role: .user,
            content: """
            Title: \(meeting.title.isEmpty ? "Untitled \(meeting.recordingKind.displayName)" : meeting.title)
            Type: \(meeting.recordingKind.displayName)
            Transcript:
            \(transcript)
            """
        )

        guard let systemMessage, let userMessage else {
            return nil
        }

        do {
            let openAI = OpenAI(apiToken: apiKey)
            let query = ChatQuery(messages: [systemMessage, userMessage], model: .gpt4_1)
            let stream: AsyncThrowingStream<ChatStreamResult, Error> = openAI.chatsStream(query: query)
            var response = ""

            for try await result in stream {
                if let content = result.choices.first?.delta.content {
                    response += content
                }
            }

            let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed.replacingOccurrences(of: "\n", with: " ")
        } catch {
            print("⚠️ Failed to generate transcript index summary: \(error)")
            return nil
        }
    }

    private func renderMarkdown(for meeting: Meeting, fileName: String) -> String {
        let dateFormatter = ISO8601DateFormatter()
        let displayFormatter = DateFormatter()
        displayFormatter.dateStyle = .full
        displayFormatter.timeStyle = .short

        let safeTitle = meeting.title.isEmpty ? "Untitled \(meeting.recordingKind.displayName)" : meeting.title
        var sections: [String] = [
            "---",
            "id: \(meeting.id.uuidString)",
            "title: \(escapedFrontmatterValue(safeTitle))",
            "date: \(dateFormatter.string(from: meeting.date))",
            "type: \(meeting.recordingKind.rawValue)",
            "speaker_you: \(escapedFrontmatterValue(meeting.speakerName(for: .mic)))",
            "speaker_them: \(escapedFrontmatterValue(meeting.speakerName(for: .system)))",
            "file: \(fileName)",
            "---",
            "",
            "# \(safeTitle)",
            "",
            "- Date: \(displayFormatter.string(from: meeting.date))",
            "- Type: \(meeting.recordingKind.displayName)",
            "- You: \(meeting.speakerName(for: .mic))",
            "- Them: \(meeting.speakerName(for: .system))",
            "",
            "## Transcript",
            "",
            meeting.timestampedLiveFormattedTranscript
        ]

        let notes = meeting.generatedNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty {
            sections.append("")
            sections.append("## Enhanced Notes")
            sections.append("")
            sections.append(notes)
        }

        let userNotes = meeting.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !userNotes.isEmpty {
            sections.append("")
            sections.append("## My Notes")
            sections.append("")
            sections.append(userNotes)
        }

        sections.append("")
        return sections.joined(separator: "\n")
    }

    private func renderIndexLine(for meeting: Meeting, fileName: String, summary: String) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"

        let safeTitle = meeting.title.isEmpty ? "Untitled \(meeting.recordingKind.displayName)" : meeting.title
        return "- \(dateFormatter.string(from: meeting.date)) | [\(safeTitle)](\(fileName)) | \(meeting.recordingKind.displayName) | \(summary) <!-- acorn:\(meeting.id.uuidString) -->"
    }

    private func ensureClaudeIndexExists(at url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else {
            return
        }

        try writeAtomically("\(claudeHeader)\n\n", to: url)
    }

    private func upsertIndexLine(_ line: String, for meetingId: UUID, in url: URL) throws {
        let marker = "<!-- acorn:\(meetingId.uuidString) -->"
        let currentContent = (try? String(contentsOf: url, encoding: .utf8)) ?? "\(claudeHeader)\n\n"
        var lines = currentContent.components(separatedBy: .newlines)

        if let existingIndex = lines.firstIndex(where: { $0.contains(marker) }) {
            lines[existingIndex] = line
        } else {
            if lines.last?.isEmpty == false {
                lines.append("")
            }
            lines.append(line)
        }

        let normalized = normalizeClaudeIndexLines(lines)
        try writeAtomically(normalized, to: url)
    }

    private func removeIndexLine(for meetingId: UUID, in url: URL) throws {
        let marker = "<!-- acorn:\(meetingId.uuidString) -->"
        let currentContent = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        guard !currentContent.isEmpty else {
            return
        }

        let lines = currentContent.components(separatedBy: .newlines).filter { !$0.contains(marker) }
        let normalized = normalizeClaudeIndexLines(lines)
        try writeAtomically(normalized, to: url)
    }

    private func removeStaleTranscriptFiles(for meetingId: UUID, keeping fileName: String, in directory: URL) throws {
        let fileManager = FileManager.default
        let candidateFiles = try fileManager.contentsOfDirectory(at: directory,
                                                                includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == "md" }
            .filter { $0.lastPathComponent != "CLAUDE.md" && $0.lastPathComponent != fileName }

        for fileURL in candidateFiles {
            guard let contents = try? String(contentsOf: fileURL, encoding: .utf8) else {
                continue
            }

            if contents.contains("id: \(meetingId.uuidString)") {
                try fileManager.removeItem(at: fileURL)
            }
        }
    }

    private func normalizeClaudeIndexLines(_ lines: [String]) -> String {
        var normalized = lines
        if normalized.first != claudeHeader {
            normalized.insert(claudeHeader, at: 0)
        }

        if normalized.count == 1 {
            normalized.append("")
        } else if normalized.indices.contains(1), !normalized[1].isEmpty {
            normalized.insert("", at: 1)
        }

        return normalized.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private func writeAtomically(_ contents: String, to url: URL) throws {
        let tempURL = url.appendingPathExtension("tmp")
        try contents.write(to: tempURL, atomically: true, encoding: .utf8)

        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.replaceItem(at: url,
                                                withItemAt: tempURL,
                                                backupItemName: nil,
                                                options: [],
                                                resultingItemURL: nil)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: url)
        }
    }

    private func buildOptionalFileName(for meeting: Meeting) -> String? {
        let transcript = meeting.liveFormattedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else {
            return nil
        }

        return resolveFileName(for: meeting)
    }

    private func resolveFileName(for meeting: Meeting) -> String {
        let baseFileName = buildFileName(for: meeting)

        guard let transcriptsDirectory = CoworkingWorkspaceManager.shared.transcriptsDirectoryURL() else {
            return baseFileName
        }

        guard CoworkingWorkspaceManager.shared.ensureTranscriptsDirectoryExists() else {
            return baseFileName
        }

        if !fileNameCollides(baseFileName, meetingId: meeting.id, in: transcriptsDirectory) {
            return baseFileName
        }

        let stem = baseFileName.replacingOccurrences(of: ".md", with: "")
        for suffix in 2...1000 {
            let candidate = "\(stem)-\(suffix).md"
            if !fileNameCollides(candidate, meetingId: meeting.id, in: transcriptsDirectory) {
                return candidate
            }
        }

        return "\(stem)-\(meeting.id.uuidString.prefix(8)).md"
    }

    private func buildFileName(for meeting: Meeting) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"

        let baseTitle = meeting.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "untitled-\(meeting.recordingKind.rawValue)"
            : meeting.title

        let slug = slugify(baseTitle)
        return "\(dateFormatter.string(from: meeting.date))-\(slug).md"
    }

    private func fileNameCollides(_ fileName: String, meetingId: UUID, in directory: URL) -> Bool {
        let fileURL = directory.appendingPathComponent(fileName)

        return CoworkingWorkspaceManager.shared.withSecurityScopedAccess(to: directory.deletingLastPathComponent()) {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return false
            }

            guard let contents = try? String(contentsOf: fileURL, encoding: .utf8) else {
                return true
            }

            return !contents.contains("id: \(meetingId.uuidString)")
        } ?? false
    }

    private func slugify(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let allowed = CharacterSet.alphanumerics
        var parts: [String] = []
        var current = ""

        for scalar in folded.unicodeScalars {
            if allowed.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                parts.append(current.lowercased())
                current = ""
            }
        }

        if !current.isEmpty {
            parts.append(current.lowercased())
        }

        return parts.isEmpty ? "untitled" : parts.joined(separator: "-")
    }

    private func fallbackSummary(for meeting: Meeting) -> String {
        let transcript = meeting.liveFormattedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = transcript.split(whereSeparator: \.isNewline).first ?? Substring(transcript.prefix(120))
        let summary = String(prefix).trimmingCharacters(in: .whitespacesAndNewlines)
        return summary.isEmpty ? "Transcript saved for future context." : summary
    }

    private func contentHash(for meeting: Meeting) -> String {
        let content = "\(meeting.recordingKind.rawValue)\n\(meeting.title)\n\(meeting.micSpeakerName)\n\(meeting.systemSpeakerName)\n\(meeting.liveFormattedTranscript)"
        let digest = SHA256.hash(data: Data(content.utf8))
        return digest.compactMap { String(format: "%02x", $0) }.joined()
    }

    private func escapedFrontmatterValue(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\""
    }
}
