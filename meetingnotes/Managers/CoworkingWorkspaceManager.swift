import AppKit
import Foundation

final class CoworkingWorkspaceManager {
    static let shared = CoworkingWorkspaceManager()

    private init() {}

    var suggestedWorkspaceURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("acord_data", isDirectory: true)
    }

    func hasConfiguredWorkspace() -> Bool {
        !UserDefaultsManager.shared.coworkingWorkspacePath.isEmpty
    }

    func workspaceRootURL() -> URL? {
        resolveWorkspaceURL()?.url
    }

    func transcriptsDirectoryURL() -> URL? {
        workspaceRootURL()?.appendingPathComponent("acorn_data", isDirectory: true)
    }

    @discardableResult
    func saveWorkspaceSelection(_ url: URL) -> Bool {
        do {
            let bookmark = try url.bookmarkData(options: [.withSecurityScope],
                                                includingResourceValuesForKeys: nil,
                                                relativeTo: nil)
            UserDefaultsManager.shared.coworkingWorkspaceBookmark = bookmark
            UserDefaultsManager.shared.coworkingWorkspacePath = url.path
            return true
        } catch {
            print("❌ Failed to save coworking workspace bookmark: \(error)")
            return false
        }
    }

    func chooseWorkspaceDirectory() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Workspace"
        panel.message = "Choose the workspace root where Acorn should save transcripts."

        if let currentWorkspace = workspaceRootURL() {
            panel.directoryURL = currentWorkspace
        } else {
            panel.directoryURL = suggestedWorkspaceURL.deletingLastPathComponent()
        }

        let response = panel.runModal()
        guard response == .OK, let selectedURL = panel.url else {
            return nil
        }

        guard saveWorkspaceSelection(selectedURL) else {
            return nil
        }

        _ = ensureTranscriptsDirectoryExists()
        return selectedURL
    }

    @discardableResult
    func ensureTranscriptsDirectoryExists() -> Bool {
        guard let transcriptsDirectory = transcriptsDirectoryURL() else {
            return false
        }

        return withSecurityScopedAccess(to: transcriptsDirectory.deletingLastPathComponent()) {
            do {
                try FileManager.default.createDirectory(at: transcriptsDirectory, withIntermediateDirectories: true)
                return true
            } catch {
                print("❌ Failed to create transcripts directory: \(error)")
                return false
            }
        } ?? false
    }

    func withSecurityScopedAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T? {
        guard let resolution = resolveWorkspaceURL() else {
            return nil
        }

        let granted = resolution.url.startAccessingSecurityScopedResource()
        defer {
            if granted {
                resolution.url.stopAccessingSecurityScopedResource()
            }
        }

        return try body()
    }

    private func resolveWorkspaceURL() -> (url: URL, isStale: Bool)? {
        let defaults = UserDefaultsManager.shared

        if let bookmark = defaults.coworkingWorkspaceBookmark {
            do {
                var isStale = false
                let url = try URL(resolvingBookmarkData: bookmark,
                                  options: [.withSecurityScope],
                                  relativeTo: nil,
                                  bookmarkDataIsStale: &isStale)

                if isStale {
                    _ = saveWorkspaceSelection(url)
                }

                if defaults.coworkingWorkspacePath != url.path {
                    defaults.coworkingWorkspacePath = url.path
                }

                return (url, isStale)
            } catch {
                print("⚠️ Failed to resolve coworking workspace bookmark: \(error)")
            }
        }

        let path = defaults.coworkingWorkspacePath
        guard !path.isEmpty else {
            return nil
        }

        let url = URL(fileURLWithPath: path, isDirectory: true)
        return (url, false)
    }
}
