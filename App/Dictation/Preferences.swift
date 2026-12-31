import Foundation
import Security

enum TranscriptionEngine: String, CaseIterable, Identifiable {
    case apple, whisper, api

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .apple: return "Apple on-device"
        case .whisper: return "Whisper (local model)"
        case .api: return "Your API key"
        }
    }
}

enum CleanupMode: String, CaseIterable, Identifiable {
    case off, anthropic, openAICompatible

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .off: return "Off"
        case .anthropic: return "Claude (Anthropic API)"
        case .openAICompatible: return "OpenAI-compatible API"
        }
    }
}

/// Dictation preferences live in the app only: the keyboard never sees API keys.
enum Prefs {
    static let engine = "engine"
    static let whisperModel = "whisperModel"
    static let language = "language"
    static let apiBaseURL = "apiBaseURL"
    static let apiModel = "apiModel"
    static let cleanupMode = "cleanupMode"
    static let cleanupModel = "cleanupModel"
    static let cleanupBaseURL = "cleanupBaseURL"
    static let cleanupChatModel = "cleanupChatModel"
    static let keepAliveMinutes = "keepAliveMinutes"

    static let defaultAPIBaseURL = "https://api.openai.com/v1"
    static let defaultAPIModel = "gpt-4o-mini-transcribe"
    static let defaultWhisperModel = "openai_whisper-base.en"
    static let defaultClaudeModel = "claude-opus-5-6"
    static let defaultChatModel = "gpt-4o-mini"

    static let whisperModels: [(id: String, label: String)] = [
        ("openai_whisper-tiny.en", "Tiny (English) · ~75 MB · fastest"),
        ("openai_whisper-base.en", "Base (English) · ~145 MB"),
        ("openai_whisper-small.en", "Small (English) · ~480 MB · accurate"),
        ("openai_whisper-base", "Base (multilingual) · ~145 MB"),
        ("openai_whisper-small", "Small (multilingual) · ~480 MB"),
        ("openai_whisper-large-v3-v20240930_turbo_632MB", "Large v3 Turbo · ~630 MB · best"),
    ]

    private static var defaults: UserDefaults { .standard }

    static func string(_ key: String, default fallback: String) -> String {
        let value = defaults.string(forKey: key) ?? ""
        return value.isEmpty ? fallback : value
    }

    static var currentEngine: TranscriptionEngine {
        TranscriptionEngine(rawValue: string(engine, default: "apple")) ?? .apple
    }

    static var currentCleanup: CleanupMode {
        CleanupMode(rawValue: string(cleanupMode, default: "off")) ?? .off
    }

    /// Minutes the microphone session stays ready after a dictation.
    /// Negative = stay ready until the app is closed (default); 0 = close at once.
    static var keepAlive: Double {
        defaults.object(forKey: keepAliveMinutes) == nil ? -1 : defaults.double(forKey: keepAliveMinutes)
    }
}

/// API keys are stored in the app's keychain, never in the shared container.
enum Keychain {
    static let transcriptionKey = "transcription-api-key"
    static let anthropicKey = "anthropic-api-key"
    static let cleanupKey = "cleanup-api-key"

    private static let service = "app.lazykeyboard"

    static func get(_ account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func set(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
