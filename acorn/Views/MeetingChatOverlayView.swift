import SwiftUI

struct MeetingChatOverlayView: View {
    @ObservedObject var viewModel: MeetingChatViewModel
    let onToggleCollapse: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ask Acorn")
                        .font(.system(size: 28, weight: .regular, design: .serif))
                        .foregroundColor(AcornTheme.primaryText)
                    Text("Grounded in the live transcript and your notes.")
                        .font(.caption)
                        .foregroundColor(AcornTheme.mutedText)
                }

                Spacer()

                if viewModel.isGenerating {
                    ProgressView()
                        .scaleEffect(0.8)
                }

                Button(action: onToggleCollapse) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(AcornTheme.mutedText)
                        .frame(width: 28, height: 28)
                        .background(.thinMaterial, in: Circle())
                        .overlay(
                            Circle()
                                .stroke(AcornTheme.hairline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            promptChips

            Divider()

            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if viewModel.messages.isEmpty {
                            Text("Ask things like “Who mentioned pricing?” or “Tell me something smart I can interject with.”")
                                .font(.callout)
                                .foregroundColor(AcornTheme.mutedText)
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
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(AcornTheme.hairline, lineWidth: 1)
                    )

                HStack {
                    Text(footerText)
                        .font(.caption)
                        .foregroundColor(footerColor)

                    Spacer()

                    if viewModel.isGenerating {
                        Button("Cancel") {
                            viewModel.cancel()
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(AcornTheme.hairline, lineWidth: 1)
                        )
                    }

                    Button("Ask") {
                        viewModel.submitCurrentInput()
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .foregroundColor(AcornTheme.primaryText)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(AcornTheme.hairline, lineWidth: 1)
                    )
                    .disabled(viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isGenerating)
                }
            }
        }
        .padding(18)
        .frame(width: 360)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(AcornTheme.hairline, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 22, x: 0, y: 14)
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
                    .background(.thinMaterial, in: Capsule())
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(AcornTheme.hairline, lineWidth: 1)
                    )
                }
            }
        }
    }

    private func messageView(_ message: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message.role == .user ? "You" : "Acorn")
                .font(.caption)
                .foregroundColor(AcornTheme.mutedText)

            Text(message.content.isEmpty && message.role == .assistant ? "Generating answer..." : message.content)
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(message.role == .user ? AcornTheme.userBubble : Color.white.opacity(0.36))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(AcornTheme.hairline, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var footerText: String {
        switch viewModel.availability {
        case .available:
            return "On-device Apple Intelligence"
        case .unavailable:
            return "Apple Intelligence unavailable"
        }
    }

    private var footerColor: Color {
        switch viewModel.availability {
        case .available:
            return .secondary
        case .unavailable:
            return .red
        }
    }
}
