import Foundation
import Security

enum Keychain {
    private static let service = "com.local.freecarassistant"

    static func save(key: String, value: String) {
        // Hardening: never overwrite a stored key with an empty value.
        // An empty in-memory value can mean the item could not be read
        // (for example an old-accessibility item while the phone was
        // locked), not that the user wants the key deleted. Deletion only
        // happens through the explicit clear action in Settings.
        guard !value.isEmpty else { return }
        delete(key: key)
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func read(key: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return ""
        }
        return value
    }

    static func delete(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum ChatProvider: String, CaseIterable, Identifiable {
    case groq
    case gemini
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .groq: return "Groq"
        case .gemini: return "Gemini"
        case .custom: return "Custom OpenAI-compatible"
        }
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    @Published var sttBaseURL: String
    @Published var sttModel: String
    @Published var sttAPIKey: String

    @Published var provider: ChatProvider

    @Published var groqBaseURL: String
    @Published var groqModel: String
    @Published var groqAPIKey: String

    @Published var geminiModel: String
    @Published var geminiAPIKey: String

    @Published var customBaseURL: String
    @Published var customModel: String
    @Published var customAPIKey: String
    @Published var reuseSTTKeyForCustom: Bool

    private init() {
        let defaults = UserDefaults.standard
        sttBaseURL = defaults.string(forKey: "sttBaseURL") ?? "https://api.groq.com/openai/v1"
        sttModel = defaults.string(forKey: "sttModel") ?? "whisper-large-v3-turbo"
        sttAPIKey = Keychain.read(key: "sttAPIKey")

        provider = ChatProvider(rawValue: defaults.string(forKey: "chatProvider") ?? "") ?? .groq

        groqBaseURL = defaults.string(forKey: "groqBaseURL") ?? "https://api.groq.com/openai/v1"
        groqModel = defaults.string(forKey: "groqModel") ?? "qwen/qwen3.8-27b"
        groqAPIKey = Keychain.read(key: "groqAPIKey")

        geminiModel = defaults.string(forKey: "geminiModel") ?? "gemini-3.8-flash"
        geminiAPIKey = Keychain.read(key: "geminiAPIKey")

        customBaseURL = defaults.string(forKey: "customBaseURL") ?? ""
        customModel = defaults.string(forKey: "customModel") ?? ""
        customAPIKey = Keychain.read(key: "customAPIKey")
        reuseSTTKeyForCustom = defaults.bool(forKey: "reuseSTTKeyForCustom")
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(sttBaseURL, forKey: "sttBaseURL")
        defaults.set(sttModel, forKey: "sttModel")
        defaults.set(provider.rawValue, forKey: "chatProvider")
        defaults.set(groqBaseURL, forKey: "groqBaseURL")
        defaults.set(groqModel, forKey: "groqModel")
        defaults.set(geminiModel, forKey: "geminiModel")
        defaults.set(customBaseURL, forKey: "customBaseURL")
        defaults.set(customModel, forKey: "customModel")
        defaults.set(reuseSTTKeyForCustom, forKey: "reuseSTTKeyForCustom")

        Keychain.save(key: "sttAPIKey", value: sttAPIKey.trimmingCharacters(in: .whitespacesAndNewlines))
        Keychain.save(key: "groqAPIKey", value: groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines))
        Keychain.save(key: "geminiAPIKey", value: geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines))
        Keychain.save(key: "customAPIKey", value: customAPIKey.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Re-reads any empty in-memory keys from Keychain. Safe to call at
    /// turn start: it never writes, so it cannot delete stored keys.
    func reloadEmptyKeysFromKeychain() {
        if sttAPIKey.isEmpty { sttAPIKey = Keychain.read(key: "sttAPIKey") }
        if groqAPIKey.isEmpty { groqAPIKey = Keychain.read(key: "groqAPIKey") }
        if geminiAPIKey.isEmpty { geminiAPIKey = Keychain.read(key: "geminiAPIKey") }
        if customAPIKey.isEmpty { customAPIKey = Keychain.read(key: "customAPIKey") }
    }

    /// Explicit user action from Settings: deletes all saved API keys.
    func clearSavedKeys() {
        for key in ["sttAPIKey", "groqAPIKey", "geminiAPIKey", "customAPIKey"] {
            Keychain.delete(key: key)
        }
        sttAPIKey = ""
        groqAPIKey = ""
        geminiAPIKey = ""
        customAPIKey = ""
    }
}
