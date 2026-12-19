import CarPlay
import UIKit

@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    /// Strong reference: the interface controller must not be deallocated
    /// while the CarPlay scene is connected.
    private var interfaceController: CPInterfaceController?
    private var lastRootKey = ""

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        lastRootKey = ""

        Task { @MainActor in
            AssistantEngine.shared.onStatusChange = { [weak self] in
                self?.refresh()
            }
        }

        // Immediately install a standard CPListTemplate as the root
        // template on the main thread. CPVoiceControlTemplate is not used
        // as (or over) the root template on iOS 17, where presenting it
        // for the audio category can leave a black screen.
        refresh()

        // Only after the root template is in place, auto-start hands-free
        // listening (start chime, then AVAudioSession + microphone), so
        // audio setup never blocks scene rendering.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard self?.interfaceController != nil else { return }
            Task { @MainActor in
                AssistantEngine.shared.startHandsFreeTurn(isFollowUp: false)
            }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
        lastRootKey = ""
        Task { @MainActor in
            AssistantEngine.shared.onStatusChange = nil
            AssistantEngine.shared.stopAll()
        }
    }

    // MARK: - Root list template

    private func refresh() {
        guard interfaceController != nil else { return }

        let state = MainActor.assumeIsolated {
            (
                status: AssistantEngine.shared.status,
                phase: AssistantEngine.shared.phase
            )
        }

        let stateTitle: String
        let tapTitle: String
        switch state.phase {
        case .idle:
            stateTitle = "Ready"
            tapTitle = "Tap to Speak"
        case .listening:
            stateTitle = "Listening..."
            tapTitle = "Stop Listening"
        case .thinking:
            stateTitle = "Thinking..."
            tapTitle = "Thinking..."
        case .speaking:
            stateTitle = "Speaking..."
            tapTitle = "Speaking..."
        }

        let rootKey = stateTitle + "|" + tapTitle + "|" + state.status
        guard rootKey != lastRootKey else { return }
        lastRootKey = rootKey

        let statusItem = CPListItem(text: stateTitle, detailText: state.status)
        statusItem.handler = { _, completion in
            Task { @MainActor in
                AssistantEngine.shared.toggle()
            }
            completion()
        }

        let tapItem = CPListItem(
            text: tapTitle,
            detailText: state.phase == .idle
                ? "Start hands-free listening"
                : "Tap to interrupt this turn"
        )
        tapItem.handler = { _, completion in
            Task { @MainActor in
                AssistantEngine.shared.toggle()
            }
            completion()
        }

        let section = CPListSection(items: [statusItem, tapItem])
        let rootListTemplate = CPListTemplate(
            title: "FreeCarAssistant",
            sections: [section]
        )
        interfaceController?.setRootTemplate(
            rootListTemplate,
            animated: false,
            completion: nil
        )

        // Keep the Now Playing template available for the spoken reply.
        _ = CPNowPlayingTemplate.shared
    }
}
