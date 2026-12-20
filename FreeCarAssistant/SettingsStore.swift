import Foundation
import Security

enum Keychain {
    private static let service = "com.local.freecarassistant"
    private static let mirroredKeys: Set<String> = ["carToken"]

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

enum AssistantVoice: String, CaseIterable, Identifiable {
    case fatima
    case zariyah
    case hamed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fatima: return "Fatima (فاطمة)"
        case .zariyah: return "Zariyah (زارية)"
        case .hamed: return "Hamed (حامد)"
        }
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    static let defaultServerURL =
        "https://racknerd-bf15b7e.tail8b8307.ts.net:8444/ask-car"

    @Published var serverURL: String
    @Published var carToken: String
    @Published var selectedVoice: AssistantVoice
    @Published var selectedLanguage: String {
        didSet {
            UserDefaults.standard.set(selectedLanguage, forKey: "selectedLanguage")
        }
    }

    var isEnglish: Bool { selectedLanguage == "en" }
    var speechLocaleIdentifier: String { isEnglish ? "en-US" : "ar-SA" }

    func toggleLanguage() {
        selectedLanguage = isEnglish ? "ar" : "en"
    }

    private init() {
        let defaults = UserDefaults.standard
        serverURL = defaults.string(forKey: "serverURL") ?? Self.defaultServerURL
        selectedVoice = AssistantVoice(
            rawValue: defaults.string(forKey: "selectedVoice") ?? ""
        ) ?? .fatima
        selectedLanguage = defaults.string(forKey: "selectedLanguage") == "en" ? "en" : "ar"
        // The token is a secret: it lives in Keychain (with the sandbox
        // mirror fallback), never hardcoded and never in UserDefaults.
        carToken = Keychain.read(key: "carToken")
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(
            serverURL.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: "serverURL"
        )
        defaults.set(selectedVoice.rawValue, forKey: "selectedVoice")
        defaults.set(selectedLanguage, forKey: "selectedLanguage")
        Keychain.save(
            key: "carToken",
            value: carToken.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Re-reads an empty in-memory token from Keychain. Safe at turn
    /// start: it never writes, so it cannot delete the stored token.
    func reloadEmptyKeysFromKeychain() {
        if carToken.isEmpty { carToken = Keychain.read(key: "carToken") }
    }

    /// Explicit user action from Settings: deletes the saved token.
    func clearSavedKeys() {
        Keychain.delete(key: "carToken")
        carToken = ""
    }
}

/// Localized strings for the two supported UI languages.
/// Arabic is the default; English mirrors every label.
enum L10n {
    static var isEnglish: Bool {
        UserDefaults.standard.string(forKey: "selectedLanguage") == "en"
    }

    static func pick(_ arabic: String, _ english: String) -> String {
        isEnglish ? english : arabic
    }

    static var idleButton: String { pick("اضغط للتحدث", "Tap to speak") }
    static var speakButton: String { pick("تحدث", "Speak") }
    static var playButton: String { pick("تشغيل", "Play") }
    static var stopButton: String { pick("إيقاف", "Stop") }
    static var ready: String { pick("جاهز", "Ready") }
    static var readyStatus: String {
        pick("جاهز — اضغط للتحدث", "Ready — tap to speak")
    }
    static var listening: String { pick("جارِ الاستماع...", "Listening...") }
    static var listeningFollowUp: String {
        pick("جارِ الاستماع لمتابعة...", "Listening for a follow-up...")
    }
    static var waitingReply: String {
        pick("جارِ انتظار الرد من الخادم...", "Waiting for reply...")
    }
    static var playingReply: String {
        pick("جارِ تشغيل الرد...", "Playing reply...")
    }
    static var transcribing: String {
        pick("جارٍ تحويل الكلام إلى نص...", "Transcribing speech...")
    }
    static var heard: String { pick("سمعت", "Heard") }
    static var reply: String { pick("الرد", "Reply") }
    static var voice: String { pick("الصوت", "Voice") }
    static var saveSettings: String { pick("حفظ الإعدادات", "Save settings") }
    static var resendLastQuestion: String {
        pick("إعادة آخر سؤال", "Resend last question")
    }
    static var replayReply: String {
        pick("إعادة تشغيل الرد", "Replay reply")
    }
}
