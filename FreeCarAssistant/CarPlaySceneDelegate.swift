import CarPlay
import UIKit

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var voiceTemplate: CPVoiceControlTemplate?
    private var isVoiceTemplatePresented = false
    private var voicePresentationFailed = false
    private var lastRootKey = ""

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        voicePresentationFailed = false
        Task { @MainActor in
            AssistantEngine.shared.onStatusChange = { [weak self] in
                self?.refresh()
            }
        }
        refresh()

        // Hands-free: tapping the FreeCarAssistant icon on CarPlay connects
        // this scene, so start listening immediately (start chime first).
        Task { @MainActor in
            AssistantEngine.shared.startHandsFreeTurn(isFollowUp: false)
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
        voiceTemplate = nil
        isVoiceTemplatePresented = false
        Task { @MainActor in
            AssistantEngine.shared.onStatusChange = nil
            AssistantEngine.shared.stopAll()
        }
    }

    // MARK: - Templates

    private func makeVoiceTemplate() -> CPVoiceControlTemplate {
        if let voiceTemplate {
            return voiceTemplate
        }
        let states = [
            CPVoiceControlState(
                identifier: AssistantPhase.listening.rawValue,
                titleVariants: ["Listening"],
                image: UIImage(systemName: "mic.fill"),
                repeats: true
            ),
            CPVoiceControlState(
                identifier: AssistantPhase.thinking.rawValue,
                titleVariants: ["Thinking"],
                image: UIImage(systemName: "ellipsis"),
                repeats: true
            ),
            CPVoiceControlState(
                identifier: AssistantPhase.speaking.rawValue,
                titleVariants: ["Speaking"],
                image: UIImage(systemName: "speaker.wave.2.fill"),
                repeats: true
            ),
            CPVoiceControlState(
                identifier: AssistantPhase.idle.rawValue,
                titleVariants: ["Ready"],
                image: UIImage(systemName: "mic"),
                repeats: false
            )
        ]
        let template = CPVoiceControlTemplate(voiceControlStates: states)
        voiceTemplate = template
        return template
    }

    private func refresh() {
        let state = MainActor.assumeIsolated {
            (
                status: AssistantEngine.shared.status,
                phase: AssistantEngine.shared.phase
            )
        }

        // Root list template: the single tap action to start, send early,
        // or interrupt a turn at any time.
        let title: String
        switch state.phase {
        case .idle:
            title = "▶ Tap to talk"
        case .listening:
            title = "⏸ Listening — tap to send"
        case .thinking:
            title = "… Thinking — tap to interrupt"
        case .speaking:
            title = "🔊 Speaking — tap to interrupt"
        }

        let item = CPListItem(text: title, detailText: state.status)
        item.handler = { _, completion in
            Task { @MainActor in
                AssistantEngine.shared.toggle()
            }
            completion()
        }

        let rootKey = title + "|" + state.status
        if rootKey != lastRootKey, !isVoiceTemplatePresented {
            lastRootKey = rootKey
            let section = CPListSection(items: [item])
            let listTemplate = CPListTemplate(title: "FreeCarAssistant", sections: [section])
            interfaceController?.setRootTemplate(listTemplate, animated: false, completion: nil)
        }

        // Voice control template: clean English listening / thinking /
        // speaking / idle states while a turn is active.
        if state.phase == .idle {
            if isVoiceTemplatePresented {
                isVoiceTemplatePresented = false
                lastRootKey = ""
                interfaceController?.dismissTemplate(animated: true, completion: nil)
                refresh()
            }
            return
        }

        let template = makeVoiceTemplate()
        if isVoiceTemplatePresented {
            template.activateVoiceControlState(withIdentifier: state.phase.rawValue)
        } else if !voicePresentationFailed {
            isVoiceTemplatePresented = true
            interfaceController?.presentTemplate(template, animated: true) { [weak self] _, error in
                guard let self else { return }
                if error != nil {
                    // Some CarPlay categories reject the voice template;
                    // the list template above remains fully functional.
                    self.isVoiceTemplatePresented = false
                    self.voicePresentationFailed = true
                } else {
                    template.activateVoiceControlState(withIdentifier: state.phase.rawValue)
                }
            }
        }

        // Keep the Now Playing template available for the spoken reply.
        _ = CPNowPlayingTemplate.shared
    }
}
