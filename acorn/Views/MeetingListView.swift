import SwiftUI

struct MeetingListView: View {
    @ObservedObject var viewModel: MeetingListViewModel
    @ObservedObject var settingsViewModel: SettingsViewModel
    @StateObject private var recordingSessionManager = RecordingSessionManager.shared
    @State private var selectedMeetingID: UUID?
    @State private var navigationPath = NavigationPath()
    
    var body: some View {
        NavigationSplitView {
            // Sidebar with meetings list
            sidebarContent
        } detail: {
            // Detail view with meeting content
            detailContent
        }
        .navigationSplitViewStyle(.balanced)
        .background(AcornTheme.windowBackground.ignoresSafeArea())
    }
    
    private var sidebarContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(AcornTheme.mutedText)
                TextField("Search meetings...", text: $viewModel.searchText)
                    .textFieldStyle(.plain)
            }
            .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AcornTheme.hairline, lineWidth: 1)
            )
            .padding(.horizontal, 14)
            .padding(.top, 12)
            
            Divider()
                .overlay(AcornTheme.hairline)
            
            Spacer().frame(height: 12) // Add space before list content

            List(selection: $selectedMeetingID) {
                // Only render meeting sections when there are meetings or loading state
                ForEach(groupedMeetings, id: \.day) { dayGroup in
                    Section {
                        ForEach(dayGroup.meetings, id: \.id) { meeting in
                            MeetingRowView(meeting: meeting, onDelete: {
                                viewModel.deleteMeeting(meeting)
                                if selectedMeetingID == meeting.id {
                                    selectedMeetingID = nil
                                }
                            })
                                .tag(meeting.id)
                        }
                        .onDelete { indexSet in
                            for index in indexSet {
                                let meetingToDelete = dayGroup.meetings[index]
                                viewModel.deleteMeeting(meetingToDelete)
                                // Clear selection if the deleted meeting was selected
                                if selectedMeetingID == meetingToDelete.id {
                                    selectedMeetingID = nil
                                }
                            }
                        }
                    } header: {
                        Text(dayGroup.day)
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                    }
                }
            }
            .overlay {
                if viewModel.filteredMeetings.isEmpty {
                    ContentUnavailableView(
                        viewModel.searchText.isEmpty ? "No Meetings Yet" : "No Results",
                        systemImage: viewModel.searchText.isEmpty ? "mic.slash" : "magnifyingglass",
                        description: Text(viewModel.searchText.isEmpty ? "Start a new meeting to begin transcribing" : "Try a different search term")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.clear)
        }
        .navigationTitle("Meetings")
        .background(
            ZStack {
                AcornTheme.sidebarBackground
                Rectangle().fill(.ultraThinMaterial.opacity(0.32))
            }
            .ignoresSafeArea()
        )
    }
    
    private var detailContent: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if let selectedMeeting {
                    MeetingDetailContentView(meeting: selectedMeeting, onDelete: {
                        // When a meeting is deleted from the detail view, clear the selection
                        self.selectedMeetingID = nil
                    })
                    .id(selectedMeeting.id) // Force recreation when selection changes
                } else {
                    ContentUnavailableView(
                        "Select a Meeting",
                        systemImage: "sidebar.leading",
                        description: Text("Choose a meeting from the sidebar to view its details")
                    )
                }
            }
            .background(AcornTheme.windowBackground.ignoresSafeArea())
            .navigationTitle("")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Spacer()

                    Button {
                        navigationPath.append("settings")
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .help("Settings")

                    Button {
                        let newMeeting = viewModel.createNewMeeting()
                        selectedMeetingID = newMeeting.id
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(recordingSessionManager.isRecording)
                    .help(recordingSessionManager.isRecording ? "Cannot create new meeting while recording is active" : "New Meeting")
                }
            }
            .navigationDestination(for: String.self) { path in
                if path == "settings" {
                    SettingsView(viewModel: settingsViewModel, navigationPath: $navigationPath)
                } else if path == "templates" {
                    TemplateListView()
                }
            }
        }
    }
    
    private var groupedMeetings: [DayGroup] {
        let calendar = Calendar.current
        let now = Date()
        
        let grouped = Dictionary(grouping: viewModel.filteredMeetings) { meeting in
            calendar.startOfDay(for: meeting.date)
        }
        
        return grouped.map { (date, meetings) in
            let dayString: String
            
            if calendar.isDateInToday(date) {
                dayString = "Today"
            } else if calendar.isDateInYesterday(date) {
                dayString = "Yesterday"
            } else if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) {
                dayString = date.formatted(.dateTime.weekday(.wide))
            } else {
                dayString = date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
            }
            
            return DayGroup(day: dayString, date: date, meetings: meetings.sorted { $0.date > $1.date })
        }.sorted { $0.date > $1.date }
    }

    private var selectedMeeting: Meeting? {
        guard let selectedMeetingID else { return nil }
        return viewModel.meetings.first(where: { $0.id == selectedMeetingID })
    }
}

struct DayGroup {
    let day: String
    let date: Date
    let meetings: [Meeting]
}

struct MeetingRowView: View {
    let meeting: Meeting
    let onDelete: () -> Void
    @StateObject private var recordingSessionManager = RecordingSessionManager.shared
    
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    if recordingSessionManager.isRecordingMeeting(meeting.id) {
                        Image(systemName: "record.circle")
                            .foregroundColor(.red)
                            .font(.headline)
                    }
                    Text(meeting.title.isEmpty ? "Untitled meeting" : meeting.title)
                        .font(.headline)
                        .lineLimit(1)
                        .foregroundColor(AcornTheme.primaryText)
                }

                HStack {
                    Text(meeting.date, style: .time)
                        .font(.caption)
                        .foregroundColor(AcornTheme.mutedText)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)

            Menu {
                Button("Delete Meeting", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(AcornTheme.mutedText)
                    .frame(width: 28, height: 28)
                    .background(.thinMaterial, in: Circle())
                    .clipShape(Circle())
            }
            .menuIndicator(.hidden)
            .menuStyle(BorderlessButtonMenuStyle())
            .buttonStyle(.plain)
            .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.35))
        )
    }
}

// MARK: - Meeting Detail Content View
// This is a refactored version of MeetingDetailView that works within the sidebar layout

struct CollapsedTranscriptChunkView: View, Equatable {
    let chunk: CollapsedTranscriptChunk
    let speakerName: String
    let showSpeakerLabel: Bool
    let isEditingSpeaker: Bool
    let speakerDraft: Binding<String>
    let onEditSpeaker: () -> Void
    let onSaveSpeaker: () -> Void
    let onCancelEditingSpeaker: () -> Void

    private var isMic: Bool {
        chunk.source == .mic
    }

    static func == (lhs: CollapsedTranscriptChunkView, rhs: CollapsedTranscriptChunkView) -> Bool {
        lhs.chunk == rhs.chunk &&
        lhs.speakerName == rhs.speakerName &&
        lhs.showSpeakerLabel == rhs.showSpeakerLabel &&
        lhs.isEditingSpeaker == rhs.isEditingSpeaker &&
        lhs.speakerDraft.wrappedValue == rhs.speakerDraft.wrappedValue
    }
    
    var body: some View {
        HStack {
            if isMic {
                Spacer(minLength: 40)
            }

            VStack(alignment: isMic ? .trailing : .leading, spacing: 6) {
                if showSpeakerLabel || isEditingSpeaker {
                    HStack(spacing: 4) {
                        if !isMic {
                            Image(systemName: chunk.source.icon)
                                .font(.caption)
                                .foregroundColor(.orange)
                        }

                        if isEditingSpeaker {
                            HStack(spacing: 4) {
                                TextField("Speaker name", text: speakerDraft)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 140)
                                    .onSubmit(onSaveSpeaker)

                                Button(action: onSaveSpeaker) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.green)
                                }
                                .buttonStyle(.plain)

                                Button(action: onCancelEditingSpeaker) {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
                            Button(action: onEditSpeaker) {
                                Text(speakerName)
                                    .font(.caption)
                                    .fontWeight(.medium)
                                    .foregroundColor(isMic ? .blue : .orange)
                            }
                            .buttonStyle(.plain)
                            .help("Rename speaker")
                        }

                        if isMic {
                            Image(systemName: chunk.source.icon)
                                .font(.caption)
                                .foregroundColor(.blue)
                        }
                    }
                }

                Text(chunk.combinedText)
                    .font(.system(size: 16, weight: .regular, design: .default))
                    .foregroundColor(AcornTheme.primaryText)
                    .multilineTextAlignment(isMic ? .trailing : .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(isMic ? AcornTheme.userBubble : Color.white.opacity(0.34))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(AcornTheme.hairline, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .frame(maxWidth: 420, alignment: isMic ? .trailing : .leading)

            if !isMic {
                Spacer(minLength: 40)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}

struct MeetingDetailContentView: View {
    @StateObject private var viewModel: MeetingViewModel
    @StateObject private var chatViewModel: MeetingChatViewModel
    @StateObject private var recordingSessionManager = RecordingSessionManager.shared
    @State private var showDeleteAlert = false
    @State private var isEditing = false
    @State private var showCopyConfirmation = false
    @State private var titleDraft: String
    @State private var editingSpeakerChunkID: UUID?
    @State private var editingSpeakerSource: AudioSource?
    @State private var speakerDraft = ""
    @State private var shouldAutoFollowTranscript = true
    @FocusState private var titleFieldFocused: Bool
    let onDelete: () -> Void
    
    init(meeting: Meeting, onDelete: @escaping () -> Void) {
        let meetingViewModel = MeetingViewModel(meeting: meeting)
        self._viewModel = StateObject(wrappedValue: meetingViewModel)
        self._chatViewModel = StateObject(wrappedValue: MeetingChatViewModel(meetingProvider: { meetingViewModel.meeting }))
        self._titleDraft = State(initialValue: meeting.title)
        self.onDelete = onDelete
    }
    
    // Computed property to determine if recording button should be disabled
    private var cannotStartRecording: Bool {
        // Disable if another meeting is recording (not this one)
        return recordingSessionManager.isRecording && !recordingSessionManager.isRecordingMeeting(viewModel.meeting.id)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {

            VStack(alignment: .leading, spacing: 8) {
                // Meeting Title with Menu
                HStack {
                    TextField("Meeting Title", text: $titleDraft)
                        .font(.system(size: 44, weight: .regular, design: .serif))
                        .foregroundColor(AcornTheme.primaryText)
                        .textFieldStyle(.plain)
                        .focused($titleFieldFocused)
                        .onChange(of: titleDraft) { _, newValue in
                            viewModel.meeting.title = newValue
                            viewModel.scheduleAutosave()
                        }
                        .onSubmit {
                            persistTitleDraft()
                        }
                    
                    Spacer()
                    
                    // Ellipsis menu
                    Menu {
                        Button("Delete Meeting", role: .destructive) {
                            showDeleteAlert = true
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 12, height: 12)
                            .foregroundColor(AcornTheme.mutedText)
                    }
                    .labelStyle(.iconOnly)
                    .menuIndicator(.hidden)
                    .menuStyle(BorderlessButtonMenuStyle())
                    .frame(width: 20, height: 20)
                }
                .padding(.bottom, 10)

                // Controls Section
                HStack {
                    // Left: Tab Toggles
                    Picker("", selection: $viewModel.selectedTab) {
                        ForEach(MeetingViewTab.allCases, id: \.self) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 260)
                    .padding(4)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(AcornTheme.hairline, lineWidth: 1)
                    )
                    
                    Spacer()
                    
                    // Right: Generate and Recording Buttons
                    HStack(spacing: 8) {
                        // Generate Button (Dropdown)
                        Menu {
                            ForEach(viewModel.templates) { template in
                                Button(template.title) {
                                    viewModel.selectedTemplateId = template.id
                                    viewModel.selectedTab = .enhancedNotes
                                    isEditing = false
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if viewModel.isGeneratingNotes {
                                    ProgressView()
                                        .scaleEffect(0.4)
                                        .frame(width: 12, height: 12)
                                } else {
                                    Image(systemName: "sparkles")
                                        .font(.caption)
                                }
                                Text("Generate")
                            }
                            .frame(minWidth: 110, minHeight: 36)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(AcornTheme.hairline, lineWidth: 1)
                            )
                            .overlay(
                                // Shimmer overlay when ready
                                Group {
                                    if viewModel.shouldAnimateGenerateButton {
                                        ShimmerOverlay(color: .green)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.meeting.transcript.isEmpty || viewModel.isGeneratingNotes || viewModel.isRecording || viewModel.isStartingRecording)
                        .help("Generate enhanced notes using a template")
                        
                        // Recording Button
                        Button(action: {
                            viewModel.toggleRecording()
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: viewModel.isRecording ? "stop.circle.fill" : "record.circle")
                                    .foregroundColor(viewModel.isRecording ? AcornTheme.accentRed : AcornTheme.accentBlue)
                                Text(viewModel.recordingButtonText)
                            }
                            .frame(minWidth: 110, minHeight: 36)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(AcornTheme.hairline, lineWidth: 1)
                            )
                            .overlay(
                                // Shimmer overlay when ready to transcribe
                                Group {
                                    if viewModel.shouldAnimateTranscribeButton {
                                        ShimmerOverlay(color: .accentColor)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(cannotStartRecording || viewModel.isValidatingKey || viewModel.isStartingRecording)
                        .help(cannotStartRecording ? "Another meeting is currently being recorded" : "Start or stop recording for this meeting")
                    }
                }
            }
            
            // Content Area with Tab-specific Headers
            VStack(alignment: .leading, spacing: 8) {
                // Tab Header with Copy and Edit buttons
                HStack(spacing: 8) {
                    Text(viewModel.selectedTab.rawValue)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(AcornTheme.mutedText)
                    
                    Spacer()

                    // Edit/Preview button (for Enhanced Notes only)
                    if viewModel.selectedTab == .enhancedNotes {
                        Button(action: {
                            isEditing.toggle()
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: isEditing ? "eye" : "pencil")
                                Text(isEditing ? "Preview" : "Edit")
                            }
                            .frame(minWidth: 75, minHeight: 24)
                            .font(.caption)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(AcornTheme.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    
                    // Copy button
                    Button(action: {
                        viewModel.copyCurrentTabContent()
                        showCopyConfirmation = true
                        
                        // Reset confirmation after 1 second
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            showCopyConfirmation = false
                        }
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: showCopyConfirmation ? "checkmark.circle.fill" : "doc.on.doc")
                                .foregroundColor(showCopyConfirmation ? .green : .primary)
                            Text(showCopyConfirmation ? "Copied!" : "Copy")
                                .foregroundColor(showCopyConfirmation ? .green : .primary)
                        }
                        .frame(minWidth: 70, minHeight: 24)
                        .font(.caption)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(AcornTheme.hairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                
                // Tab Content
                switch viewModel.selectedTab {
                case .myNotes:
                    myNotesView
                case .transcript:
                    transcriptView
                case .enhancedNotes:
                    enhancedNotesView
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding()
        .background(AcornTheme.windowBackground)
        .alert("Error", isPresented: .constant(viewModel.errorMessage != nil)) {
            Button("OK") {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("Delete Meeting", isPresented: $showDeleteAlert) {
            Button("Delete", role: .destructive) {
                viewModel.deleteMeeting()
                onDelete()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Are you sure you want to delete this meeting? This action cannot be undone.")
        }
        .onChange(of: titleFieldFocused) { _, isFocused in
            if !isFocused {
                persistTitleDraft()
            }
        }
        .onChange(of: viewModel.meeting.title) { _, newValue in
            if !titleFieldFocused && titleDraft != newValue {
                titleDraft = newValue
            }
        }
        .onDisappear {
            persistTitleDraft()
            // Auto-delete empty meetings when leaving, otherwise save
            viewModel.deleteIfEmpty()
        }
    }
    
    // MARK: - Content Views
    
    private var myNotesView: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextEditor(text: Binding(
                get: { viewModel.meeting.userNotes },
                set: {
                    viewModel.meeting.userNotes = $0
                    viewModel.scheduleAutosave()
                }
            ))
                .font(.body)
                .padding(8)
                .scrollContentBackground(.hidden)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(AcornTheme.hairline, lineWidth: 1)
                )
                .frame(maxHeight: .infinity)
        }
    }
    
    private var transcriptView: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .topTrailing) {
                ScrollView {
                    if viewModel.transcriptRows.isEmpty {
                        Text("Transcript will appear here...")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                            .foregroundColor(.secondary)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(viewModel.transcriptRows) { row in
                                CollapsedTranscriptChunkView(
                                    chunk: row.chunk,
                                    speakerName: row.speakerName,
                                    showSpeakerLabel: row.showSpeakerLabel,
                                    isEditingSpeaker: editingSpeakerChunkID == row.chunk.id,
                                    speakerDraft: Binding(
                                        get: { speakerDraft },
                                        set: { speakerDraft = $0 }
                                    ),
                                    onEditSpeaker: {
                                        beginEditingSpeaker(for: row.chunk)
                                    },
                                    onSaveSpeaker: saveEditedSpeaker,
                                    onCancelEditingSpeaker: cancelSpeakerEditing
                                )
                                .equatable()
                                .id(row.id)
                            }
                        }
                        .padding()
                        .padding(.bottom, chatViewModel.isPresented ? 410 : 90)
                    }
                }
                .frame(maxHeight: .infinity)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .stroke(AcornTheme.hairline, lineWidth: 1)
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { _ in
                            shouldAutoFollowTranscript = false
                        }
                )
                .onAppear {
                    shouldAutoFollowTranscript = true
                    scrollToLatestTranscriptRow(with: proxy, animated: false)
                }
                .onChange(of: viewModel.transcriptRows.count) { _, _ in
                    guard shouldAutoFollowTranscript else { return }
                    scrollToLatestTranscriptRow(with: proxy, animated: true)
                }
                .background(
                    GeometryReader { geometry in
                        Color.clear
                            .onChange(of: geometry.size) { _, newSize in
                                guard shouldAutoFollowTranscript else { return }
                                DispatchQueue.main.async {
                                    scrollToLatestTranscriptRow(with: proxy, animated: false)
                                }
                            }
                    }
                )

                if chatViewModel.isPresented {
                    MeetingChatOverlayView(viewModel: chatViewModel) {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            chatViewModel.isPresented = false
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    collapsedChatDock
                        .padding(.trailing, 16)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if !shouldAutoFollowTranscript, let lastRow = viewModel.transcriptRows.last {
                    Button {
                        shouldAutoFollowTranscript = true
                        scrollToLatestTranscriptRow(with: proxy, animated: true)
                    } label: {
                        Label("Latest", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(.thinMaterial, in: Capsule())
                            .foregroundColor(AcornTheme.primaryText)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(AcornTheme.hairline, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, chatViewModel.isPresented ? 392 : 312)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .id(lastRow.id)
                }
            }
        }
    }
    
    private var enhancedNotesView: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isEditing {
                TextEditor(text: Binding(
                    get: { viewModel.meeting.generatedNotes },
                    set: {
                        viewModel.meeting.generatedNotes = $0
                        viewModel.scheduleAutosave()
                    }
                ))
                    .font(.body)
                    .padding(8)
                    .scrollContentBackground(.hidden)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(AcornTheme.hairline, lineWidth: 1)
                    )
                    .frame(maxHeight: .infinity)
            } else {
                RenderedNotesView(text: viewModel.meeting.generatedNotes)
                    .font(.body)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(AcornTheme.hairline, lineWidth: 1)
                    )
                    .frame(maxHeight: .infinity)
            }
        }
    }

    private var collapsedChatDock: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) {
                chatViewModel.isPresented = true
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "bubble.right")
                    .foregroundColor(AcornTheme.accentBlue)
                Text("Ask Acorn")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(AcornTheme.primaryText)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(AcornTheme.mutedText)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(width: 280)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(AcornTheme.hairline, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 18, x: 0, y: 10)
        }
        .buttonStyle(.plain)
    }

    private func beginEditingSpeaker(for chunk: CollapsedTranscriptChunk) {
        editingSpeakerChunkID = chunk.id
        editingSpeakerSource = chunk.source
        speakerDraft = viewModel.meeting.speakerName(for: chunk.source)
    }

    private func saveEditedSpeaker() {
        guard let source = editingSpeakerSource else {
            cancelSpeakerEditing()
            return
        }

        let trimmed = speakerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? (source == .mic ? "You" : "Them") : trimmed

        switch source {
        case .mic:
            viewModel.meeting.micSpeakerName = resolvedName
        case .system:
            viewModel.meeting.systemSpeakerName = resolvedName
        }

        viewModel.saveMeeting()
        cancelSpeakerEditing()
    }

    private func cancelSpeakerEditing() {
        editingSpeakerChunkID = nil
        editingSpeakerSource = nil
        speakerDraft = ""
    }

    private func persistTitleDraft() {
        let trimmedDraft = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentTitle = viewModel.meeting.title.trimmingCharacters(in: .whitespacesAndNewlines)

        guard trimmedDraft != currentTitle else { return }
        viewModel.meeting.title = titleDraft
        viewModel.saveMeeting()
    }

    private func scrollToLatestTranscriptRow(with proxy: ScrollViewProxy, animated: Bool) {
        guard let lastRow = viewModel.transcriptRows.last else { return }
        let action = {
            proxy.scrollTo(lastRow.id, anchor: .bottom)
        }

        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                action()
            }
        } else {
            action()
        }
    }
}

// MARK: - Shimmer Overlay
struct ShimmerOverlay: View {
    let color: Color
    
    init(color: Color = .green) {
        self.color = color
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(
                LinearGradient(
                    gradient: Gradient(colors: [Color.clear, color.opacity(0.08), Color.clear]),
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        .allowsHitTesting(false)
    }
}

#Preview {
    MeetingListView(viewModel: MeetingListViewModel(), settingsViewModel: SettingsViewModel())
}
