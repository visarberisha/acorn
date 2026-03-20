// UserDefaultsManager.swift
// Manages non-sensitive app settings using UserDefaults

import Foundation

/// Manages non-sensitive app settings using UserDefaults
class UserDefaultsManager {
    static let shared = UserDefaultsManager()
    
    private let userDefaults = UserDefaults.standard
    
    private init() {}
    
    // MARK: - Keys
    private enum Keys {
        static let userBlurb = "userBlurb"
        static let systemPrompt = "systemPrompt"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let hasAcceptedTerms = "hasAcceptedTerms"
        static let selectedTemplateId = "selectedTemplateId"
        static let coworkingWorkspacePath = "coworkingWorkspacePath"
        static let coworkingWorkspaceBookmark = "coworkingWorkspaceBookmark"
        static let localLLMModelPath = "localLLMModelPath"
        static let localLLMBinaryPath = "localLLMBinaryPath"
        static let localLLMQualityPreset = "localLLMQualityPreset"
        static let localLLMIncludePartialTranscript = "localLLMIncludePartialTranscript"
    }
    
    // MARK: - User Blurb
    var userBlurb: String {
        get { userDefaults.string(forKey: Keys.userBlurb) ?? "" }
        set { userDefaults.set(newValue, forKey: Keys.userBlurb) }
    }
    
    // MARK: - System Prompt
    var systemPrompt: String {
        get { 
            let stored = userDefaults.string(forKey: Keys.systemPrompt)
            return stored?.isEmpty == false ? stored! : Settings.defaultSystemPrompt()
        }
        set { userDefaults.set(newValue, forKey: Keys.systemPrompt) }
    }
    
    // MARK: - Onboarding Status
    var hasCompletedOnboarding: Bool {
        get { userDefaults.bool(forKey: Keys.hasCompletedOnboarding) }
        set { userDefaults.set(newValue, forKey: Keys.hasCompletedOnboarding) }
    }
    
    // MARK: - Terms Acceptance
    var hasAcceptedTerms: Bool {
        get { userDefaults.bool(forKey: Keys.hasAcceptedTerms) }
        set { userDefaults.set(newValue, forKey: Keys.hasAcceptedTerms) }
    }
    
    // MARK: - Selected Template ID
    var selectedTemplateId: UUID? {
        get { 
            guard let uuidString = userDefaults.string(forKey: Keys.selectedTemplateId) else { return nil }
            return UUID(uuidString: uuidString)
        }
        set { 
            if let uuid = newValue {
                userDefaults.set(uuid.uuidString, forKey: Keys.selectedTemplateId)
            } else {
                userDefaults.removeObject(forKey: Keys.selectedTemplateId)
            }
        }
    }

    // MARK: - Coworking Workspace
    var coworkingWorkspacePath: String {
        get { userDefaults.string(forKey: Keys.coworkingWorkspacePath) ?? "" }
        set { userDefaults.set(newValue, forKey: Keys.coworkingWorkspacePath) }
    }

    var coworkingWorkspaceBookmark: Data? {
        get { userDefaults.data(forKey: Keys.coworkingWorkspaceBookmark) }
        set {
            if let newValue {
                userDefaults.set(newValue, forKey: Keys.coworkingWorkspaceBookmark)
            } else {
                userDefaults.removeObject(forKey: Keys.coworkingWorkspaceBookmark)
            }
        }
    }

    // MARK: - Local LLM
    var localLLMModelPath: String {
        get { userDefaults.string(forKey: Keys.localLLMModelPath) ?? "" }
        set { userDefaults.set(newValue, forKey: Keys.localLLMModelPath) }
    }

    var localLLMBinaryPath: String {
        get { userDefaults.string(forKey: Keys.localLLMBinaryPath) ?? "" }
        set { userDefaults.set(newValue, forKey: Keys.localLLMBinaryPath) }
    }

    var localLLMQualityPreset: String {
        get { userDefaults.string(forKey: Keys.localLLMQualityPreset) ?? LocalLLMQualityPreset.balanced.rawValue }
        set { userDefaults.set(newValue, forKey: Keys.localLLMQualityPreset) }
    }

    var localLLMQualityPresetEnum: LocalLLMQualityPreset {
        get { LocalLLMQualityPreset(rawValue: localLLMQualityPreset) ?? .balanced }
        set { localLLMQualityPreset = newValue.rawValue }
    }

    var localLLMIncludePartialTranscript: Bool {
        get {
            if userDefaults.object(forKey: Keys.localLLMIncludePartialTranscript) == nil {
                return false
            }
            return userDefaults.bool(forKey: Keys.localLLMIncludePartialTranscript)
        }
        set { userDefaults.set(newValue, forKey: Keys.localLLMIncludePartialTranscript) }
    }
}
