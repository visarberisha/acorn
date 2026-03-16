import Foundation
import SwiftUI
import Combine
import PostHog

@MainActor
class MeetingListViewModel: ObservableObject {
    @Published var meetings: [Meeting] = []
    @Published var errorMessage: String?
    @Published var searchText: String = ""
    
    private var cancellables = Set<AnyCancellable>()
    private let recordingSessionManager = RecordingSessionManager.shared
    
    // Computed property to filter meetings based on search text
    var filteredMeetings: [Meeting] {
        guard !searchText.isEmpty else { return meetings }
        
        return meetings.filter { meeting in
            // Search in title
            meeting.title.localizedCaseInsensitiveContains(searchText) ||
            // Search in user notes
            meeting.userNotes.localizedCaseInsensitiveContains(searchText) ||
            // Search in generated notes
            meeting.generatedNotes.localizedCaseInsensitiveContains(searchText) ||
            // Search in transcript text
            meeting.transcriptChunks.contains { chunk in
                chunk.text.localizedCaseInsensitiveContains(searchText)
            }
        }
    }
    
    init() {
        loadMeetings()
        
        // Listen for saved meeting notifications to refresh the list
        NotificationCenter.default.publisher(for: .meetingSaved)
            .sink { [weak self] notification in
                guard let self else { return }
                if let savedMeeting = notification.object as? Meeting {
                    print("🔔 Meeting saved notification received. Updating meetings list...")
                    self.upsertMeeting(savedMeeting)
                } else {
                    self.loadMeetings()
                }
            }
            .store(in: &cancellables)
        
        NotificationCenter.default.publisher(for: .meetingDeleted)
            .sink { [weak self] notification in
                guard let self else { return }
                if let deletedMeeting = notification.object as? Meeting {
                    print("🔔 Meeting deleted notification received. Removing meeting from list...")
                    self.meetings.removeAll { $0.id == deletedMeeting.id }
                } else {
                    self.loadMeetings()
                }
            }
            .store(in: &cancellables)
    }
    
    func loadMeetings() {
        errorMessage = nil
        
        DispatchQueue.main.async { [weak self] in
            let loadedMeetings = LocalStorageManager.shared.loadMeetings()
            print("📋 Loaded \(loadedMeetings.count) meetings")
            self?.meetings = loadedMeetings
        }
    }
    
    func deleteMeeting(_ meeting: Meeting) {
        meetings.removeAll { $0.id == meeting.id }
        _ = LocalStorageManager.shared.deleteMeeting(meeting)
    }
    
    func createNewMeeting() -> Meeting {
        let newMeeting = LocalStorageManager.shared.saveMeeting(Meeting()) ?? Meeting()
        upsertMeeting(newMeeting)
        // Track meeting creation event
        PostHogSDK.shared.capture("meeting_created")
        return newMeeting
    }

    private func upsertMeeting(_ meeting: Meeting) {
        if let index = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[index] = meeting
        } else {
            meetings.append(meeting)
        }

        meetings.sort { $0.date > $1.date }
    }
}
