import Foundation

public enum AIProvider: String, CaseIterable, Identifiable {
    case groq = "Groq"
    case openAI = "OpenAI"
    case gemini = "Gemini"

    public var id: String { rawValue }

    public static let userDefaultsKey = "com.glossa.macos.selectedProvider"
    public static let legacyUserDefaultsKey = "com.lingobar.macos.selectedProvider"
    public static let selectedModelKeyPrefix = "com.glossa.macos.selectedModel."
    public static let legacySelectedModelKeyPrefix = "com.lingobar.macos.selectedModel."

    public var displayName: String {
        switch self {
        case .groq:
            return "Groq"
        case .openAI:
            return "OpenAI"
        case .gemini:
            return "Gemini"
        }
    }

    public var keychainAccount: String {
        switch self {
        case .groq:
            return "GROQ_API_KEY"
        case .openAI:
            return "OPENAI_API_KEY"
        case .gemini:
            return "GEMINI_API_KEY"
        }
    }

    public var chatEndpoint: URL {
        switch self {
        case .groq:
            return URL(string: "https://api.groq.com/openai/v1/chat/completions")!
        case .openAI:
            return URL(string: "https://api.openai.com/v1/chat/completions")!
        case .gemini:
            return URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")!
        }
    }

    public var validationEndpoint: URL {
        switch self {
        case .groq:
            return URL(string: "https://api.groq.com/openai/v1/models")!
        case .openAI:
            return URL(string: "https://api.openai.com/v1/models")!
        case .gemini:
            return URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/models")!
        }
    }

    public var defaultModel: String {
        switch self {
        case .groq:
            return "openai/gpt-oss-120b"
        case .openAI:
            return "gpt-4o-mini"
        case .gemini:
            return "gemini-3.5-flash-lite"
        }
    }

    public var models: [String] {
        switch self {
        case .groq:
            return ["openai/gpt-oss-120b", "openai/gpt-oss-20b"]
        case .openAI:
            return ["gpt-4o-mini", "gpt-4o"]
        case .gemini:
            return ["gemini-3.5-flash-lite", "gemini-3.6-flash", "gemini-3.8-flash", "gemini-3.1-flash-lite"]
        }
    }

    /// Gemini models that think before answering; the thinking counts against the token limit.
    private func isThinkingGemini(_ model: String) -> Bool {
        self == .gemini && (model == "gemini-3.6-flash" || model == "gemini-3.8-flash")
    }

    /// Token limit for a translation or polish reply.
    public func replyTokenLimit(model: String) -> Int {
        isThinkingGemini(model) ? 4096 : 1024
    }

    /// `gemini-3.8-flash` can take most of a minute before its first words.
    public func requestTimeout(model: String, standard: TimeInterval) -> TimeInterval {
        self == .gemini && model == "gemini-3.8-flash" ? max(standard, 60) : standard
    }

    /// Body of an OpenAI-compatible chat request, including per-model settings.
    public func chatBody(model: String, prompt: String, maxTokens: Int, stream: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "user", "content": prompt]
            ],
            "temperature": 0.2,
            "max_tokens": maxTokens,
            "stream": stream
        ]
        // gpt-oss reasons before answering and those tokens count against max_tokens
        if self == .groq && model.hasPrefix("openai/gpt-oss") {
            body["reasoning_effort"] = "low"
            body["include_reasoning"] = false
        }
        if isThinkingGemini(model) {
            body["reasoning_effort"] = "low"
        }
        return body
    }

    public var consoleUrl: URL {
        switch self {
        case .groq:
            return URL(string: "https://console.groq.com/keys")!
        case .openAI:
            return URL(string: "https://platform.openai.com/api-keys")!
        case .gemini:
            return URL(string: "https://aistudio.google.com/app/apikey")!
        }
    }

    public var keyPlaceholder: String {
        switch self {
        case .groq:
            return "gsk_..."
        case .openAI:
            return "sk-..."
        case .gemini:
            return "AIzaSy..."
        }
    }

    public var keyPromptTitle: String {
        switch self {
        case .groq:
            return "Groq API Key:"
        case .openAI:
            return "OpenAI API Key:"
        case .gemini:
            return "Gemini API Key:"
        }
    }

    public var selectedModel: String {
        get {
            let key = Self.selectedModelKeyPrefix + rawValue
            if let saved = UserDefaults.standard.string(forKey: key), models.contains(saved) {
                return saved
            }
            // Fallback to legacy key and auto-migrate
            let legacyKey = Self.legacySelectedModelKeyPrefix + rawValue
            if let legacySaved = UserDefaults.standard.string(forKey: legacyKey), models.contains(legacySaved) {
                UserDefaults.standard.set(legacySaved, forKey: key)
                return legacySaved
            }
            // Fallback to defaultModel if unconfigured or previously set to an invalid/stale model
            UserDefaults.standard.set(defaultModel, forKey: key)
            return defaultModel
        }
        set {
            let key = Self.selectedModelKeyPrefix + rawValue
            let valueToSave = models.contains(newValue) ? newValue : defaultModel
            UserDefaults.standard.set(valueToSave, forKey: key)
        }
    }

    public static var current: AIProvider {
        get {
            if let saved = UserDefaults.standard.string(forKey: userDefaultsKey),
               let provider = AIProvider(rawValue: saved) {
                return provider
            }
            // Fallback to legacy key and auto-migrate
            if let legacySaved = UserDefaults.standard.string(forKey: legacyUserDefaultsKey),
               let provider = AIProvider(rawValue: legacySaved) {
                UserDefaults.standard.set(legacySaved, forKey: userDefaultsKey)
                return provider
            }
            return .groq
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: userDefaultsKey)
        }
    }
}
