import Foundation

struct Settings: Codable {
    // Only store API key in memory - will be loaded from keychain when needed
    var openAIKey: String = ""
    
    // Computed properties that access UserDefaults
    var userBlurb: String {
        get { UserDefaultsManager.shared.userBlurb }
        set { UserDefaultsManager.shared.userBlurb = newValue }
    }
    
    var systemPrompt: String {
        get { UserDefaultsManager.shared.systemPrompt }
        set { UserDefaultsManager.shared.systemPrompt = newValue }
    }
    
    var selectedTemplateId: UUID? {
        get { UserDefaultsManager.shared.selectedTemplateId }
        set { UserDefaultsManager.shared.selectedTemplateId = newValue }
    }

    var coworkingWorkspacePath: String {
        get { UserDefaultsManager.shared.coworkingWorkspacePath }
        set { UserDefaultsManager.shared.coworkingWorkspacePath = newValue }
    }
    
    var hasCompletedOnboarding: Bool {
        get { UserDefaultsManager.shared.hasCompletedOnboarding }
        set { UserDefaultsManager.shared.hasCompletedOnboarding = newValue }
    }
    
    var hasAcceptedTerms: Bool {
        get { UserDefaultsManager.shared.hasAcceptedTerms }
        set { UserDefaultsManager.shared.hasAcceptedTerms = newValue }
    }

    var localLLMModelPath: String {
        get { UserDefaultsManager.shared.localLLMModelPath }
        set { UserDefaultsManager.shared.localLLMModelPath = newValue }
    }

    var localLLMBinaryPath: String {
        get { UserDefaultsManager.shared.localLLMBinaryPath }
        set { UserDefaultsManager.shared.localLLMBinaryPath = newValue }
    }

    var localLLMQualityPreset: LocalLLMQualityPreset {
        get {
            LocalLLMQualityPreset(rawValue: UserDefaultsManager.shared.localLLMQualityPreset) ?? .balanced
        }
        set { UserDefaultsManager.shared.localLLMQualityPreset = newValue.rawValue }
    }

    var localLLMIncludePartialTranscript: Bool {
        get { UserDefaultsManager.shared.localLLMIncludePartialTranscript }
        set { UserDefaultsManager.shared.localLLMIncludePartialTranscript = newValue }
    }
    
    // System prompt default loading
    static func defaultSystemPrompt() -> String {
        guard let path = Bundle.main.path(forResource: "DefaultSystemPrompt", ofType: "txt"),
              let content = try? String(contentsOfFile: path) else {
            return "You are a helpful assistant that creates comprehensive meeting notes from transcript data."
        }
        return content
    }
    
    // Add a computed property for the full prompt
    var fullSystemPrompt: String {
        let defaultPrompt = Settings.defaultSystemPrompt()
        if userBlurb.isEmpty {
            return defaultPrompt
        }
        return "\(defaultPrompt)\n\nContext about the user: \(userBlurb)"
    }
    
    // Template processing method
    static func processTemplate(_ template: String, with variables: [String: String]) -> String {
        var result = template
        for (key, value) in variables {
            result = result.replacingOccurrences(of: "{{\(key)}}", with: value)
        }
        return result
    }
    
    init(openAIKey: String = "") {
        self.openAIKey = openAIKey
    }
    
    // MARK: - Codable conformance for API key only
    private enum CodingKeys: String, CodingKey {
        case openAIKey
    }
} 
