import AppIntents
import Foundation

/// Siri / Shortcuts entry point: opens the app and immediately starts the
/// existing hands-free voice turn flow.
struct StartVoiceAssistantIntent: AppIntent {
    static var title: LocalizedStringResource = "Start CarAssist"
    static var description = IntentDescription(
        "Opens CarAssist and starts listening for a voice question."
    )
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AssistantEngine.shared.startHandsFreeTurn(isFollowUp: false)
        return .result()
    }
}

struct FreeCarAssistantShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartVoiceAssistantIntent(),
            phrases: [
                "Start \(.applicationName)",
                "Open \(.applicationName)",
                "Talk to \(.applicationName)"
            ],
            shortTitle: "Start CarAssist",
            systemImageName: "mic.fill"
        )
    }
}
