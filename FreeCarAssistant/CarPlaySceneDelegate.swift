import CarPlay
import UIKit

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        Task { @MainActor in
            AssistantEngine.shared.onStatusChange = { [weak self] in
                self?.refresh()
            }
        }
        refresh()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
        Task { @MainActor in
            AssistantEngine.shared.onStatusChange = nil
            AssistantEngine.shared.stopAll()
        }
    }

    private func refresh() {
        let state = MainActor.assumeIsolated {
            (
                status: AssistantEngine.shared.status,
                isRecording: AssistantEngine.shared.isRecording,
                isBusy: AssistantEngine.shared.isBusy
            )
        }

        let title: String
        if state.isRecording {
            title = "⏸ Stop and send"
        } else if state.isBusy {
            title = "… Working"
        } else {
            title = "▶ Tap to talk"
        }

        let item = CPListItem(text: title, detailText: state.status)
        item.handler = { _, completion in
            Task { @MainActor in
                AssistantEngine.shared.toggle()
            }
            completion()
        }

        let section = CPListSection(items: [item])
        let template = CPListTemplate(title: "FreeCarAssistant", sections: [section])
        interfaceController?.setRootTemplate(template, animated: false, completion: nil)

        // Keep the Now Playing template available for the spoken reply.
        _ = CPNowPlayingTemplate.shared
    }
}
