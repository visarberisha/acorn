import SwiftUI

struct MeetingChatOverlayView: View {
    @ObservedObject var viewModel: MeetingChatViewModel
    let onCitationTapped: (ChatCitation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ask Acorn")
                        .font(.headline)
                    Text("Grounded in the live transcript and your notes.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                if viewModel.isGenerating {
                    ProgressView()
                        .scaleEffect(0.8)
                }
            }

            promptChips

            Divider()

            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if viewModel.messages.isEmpty {
                            Text("Ask things like “Who mentioned pricing?” or “Tell me something smart I can interject with.”")
                                .font(.callout)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(viewModel.messages) { message in
                                messageView(message)
                                    .id(message.id)
                            }
                        }
                    }
                    .padding(.trailing, 6)
                }
                .onChange(of: viewModel.messages.count) { _, _ in
                    if let lastMessage = viewModel.messages.last {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            scrollProxy.scrollTo(lastMessage.id, anchor: .bottom)
                        }
                    }
                }
            }

            if let errorMessage = viewModel.errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $viewModel.inputText)
                    .font(.body)
                    .frame(minHeight: 70, maxHeight: 110)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color.white.opacity(0.9))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.black.opacity(0.08), lineWidth: 1)
                    )

                HStack {
                    Text("Fully local")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Spacer()

                    if viewModel.isGenerating {
                        Button("Cancel") {
                            viewModel.cancel()
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.red.opacity(0.12))
                        .clipShape(Capsule())
                    }

                    Button("Ask") {
                        viewModel.submitCurrentInput()
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.black)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                    .disabled(viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isGenerating)
                }
            }
        }
        .padding(18)
        .frame(width: 360)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.97, green: 0.96, blue: 0.92), Color.white],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.black.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 16, x: 0, y: 8)
    }

    private var promptChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(viewModel.suggestedPrompts, id: \.self) { prompt in
                    Button(prompt) {
                        viewModel.submit(prompt)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.12))
                    .clipShape(Capsule())
                }
            }
        }
    }

    private func messageView(_ message: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message.role == .user ? "You" : "Acorn")
                .font(.caption)
                .foregroundColor(.secondary)

            Text(message.content.isEmpty && message.role == .assistant ? "Generating answer..." : message.content)
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(message.role == .user ? Color.black.opacity(0.06) : Color.teal.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            if message.role == .assistant && !message.citations.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Evidence")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)

                    ForEach(message.citations) { citation in
                        Button {
                            onCitationTapped(citation)
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: citation.transcriptTurnID == nil ? "note.text" : "clock.arrow.circlepath")
                                    .foregroundColor(.orange)
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(citationTitle(citation))
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.primary)
                                    Text(citation.preview)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.white.opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func citationTitle(_ citation: ChatCitation) -> String {
        var parts: [String] = []
        if let start = citation.startTimestamp, let end = citation.endTimestamp {
            parts.append("\(timestamp(from: start))-\(timestamp(from: end))")
        }
        if let speaker = citation.speaker {
            parts.append(speaker)
        }
        return parts.isEmpty ? "My Notes" : parts.joined(separator: " • ")
    }

    private func timestamp(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}
