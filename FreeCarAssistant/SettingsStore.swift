import Foundation
import Security

enum Keychain {
    private static let service = "com.local.freecarassistant"
    private static let mirroredKeys: Set<String> = ["sttAPIKey", "groqAPIKey"]

    /// Saves a non-empty key without ever deleting the existing item.
    ///
    /// Lookup matches only class, service, and account (never
    /// `kSecAttrAccessible`, which would make an existing item with a
    /// different accessibility invisible and look like it disappeared).
    /// `SecItemUpdate` runs first; `SecItemAdd` with
    /// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` runs only when
    /// the update returns `errSecItemNotFound`. Empty or whitespace values
    /// never overwrite a stored key.
    static func save(key: String, value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }

        let lookupQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(
            lookupQuery as CFDictionary,
            updateAttributes as CFDictionary
        )
        if updateStatus == errSecItemNotFound {
            var addQuery = lookupQuery
            addQuery[kSecAttrAccessible as String] =
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            addQuery[kSecValueData as String] = data
            SecItemAdd(addQuery as CFDictionary, nil)
        }

        // Mirror STT/Groq keys to the sandbox fallback file regardless of
        // the Keychain result, so a TrollStore entitlement error cannot
        // lose them.
        mirrorSave(key: key, value: trimmed)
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
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess,
           let data = item as? Data,
           let value = String(data: data, encoding: .utf8),
           !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return value
        }
        // Fallback: errSecItemNotFound or an entitlement error under
        // TrollStore must not make a saved STT/Groq key disappear.
        return mirrorRead(key: key)
    }

    /// Only called from the explicit "Clear Keys" button in Settings.
    /// This is the sole SecItemDelete call site in the app.
    static func delete(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        mirrorDelete(key: key)
    }

    // MARK: - Application Support mirror fallback (STT and Groq keys)

    private static var mirrorFileURL: URL? {
        guard let directory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        return directory.appendingPathComponent("api-keys.json")
    }

    private static func mirrorReadAll() -> [String: String] {
        guard let url = mirrorFileURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func mirrorRead(key: String) -> String {
        guard mirroredKeys.contains(key) else { return "" }
        return mirrorReadAll()[key] ?? ""
    }

    private static func mirrorSave(key: String, value: String) {
        guard mirroredKeys.contains(key),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = mirrorFileURL else { return }
        var all = mirrorReadAll()
        all[key] = value
        mirrorWrite(all, to: url)
    }

    private static func mirrorDelete(key: String) {
        guard mirroredKeys.contains(key), let url = mirrorFileURL else { return }
        var all = mirrorReadAll()
        all.removeValue(forKey: key)
        if all.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            mirrorWrite(all, to: url)
        }
    }

    private static func mirrorWrite(_ all: [String: String], to url: URL) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        var resourceURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? resourceURL.setResourceValues(values)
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
