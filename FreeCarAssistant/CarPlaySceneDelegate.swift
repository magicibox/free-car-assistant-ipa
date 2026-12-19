import CarPlay
import UIKit

@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    /// Strong reference: the interface controller must not be deallocated
    /// while the CarPlay scene is connected.
    private var interfaceController: CPInterfaceController?
    private var lastRootKey = ""

    // MARK: - CPTemplateApplicationSceneDelegate (both connect variants)

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        DiagnosticsLog.log(
            "scene willConnectTo role=\(session.role.rawValue) sceneClass=\(type(of: scene))"
        )
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        DiagnosticsLog.log("didConnect(interfaceController:)")
        handleConnect(interfaceController)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController,
        to window: CPWindow
    ) {
        DiagnosticsLog.log("didConnect(interfaceController:to:)")
        handleConnect(interfaceController)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController
    ) {
        handleDisconnect(interfaceController)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController,
        from window: CPWindow
    ) {
        handleDisconnect(interfaceController)
    }

    // MARK: - Connect / disconnect

    private func handleConnect(_ interfaceController: CPInterfaceController) {
        // Both delegate variants can fire for one connection; only the
        // first one installs the root template and starts listening.
        if self.interfaceController === interfaceController {
            return
        }
        self.interfaceController = interfaceController
        lastRootKey = ""

        // Synchronously install a non-empty CPListTemplate root on the
        // main thread before any audio session work. The initial template
        // is built without touching the main-actor engine, so nothing can
        // block or trap scene rendering.
        installRootTemplate(
            stateTitle: "Ready",
            tapTitle: "Tap to Speak",
            status: "Ready"
        )

        Task { @MainActor in
            AssistantEngine.shared.onStatusChange = { [weak self] in
                self?.refresh()
            }
        }

        // Only after the root template is in place, auto-start hands-free
        // listening (start chime, then AVAudioSession + microphone).
        DiagnosticsLog.log("auto-start listening scheduled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard self?.interfaceController === interfaceController else {
                DiagnosticsLog.log("auto-start skipped: scene disconnected")
                return
            }
            DiagnosticsLog.log("auto-start listening starting")
            Task { @MainActor in
                AssistantEngine.shared.startHandsFreeTurn(isFollowUp: false)
            }
        }
    }

    private func handleDisconnect(_ interfaceController: CPInterfaceController) {
        guard self.interfaceController === interfaceController else { return }
        self.interfaceController = nil
        lastRootKey = ""
        Task { @MainActor in
            AssistantEngine.shared.onStatusChange = nil
            AssistantEngine.shared.stopAll()
        }
    }

    // MARK: - Root list template

    private func refresh() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let phase = AssistantEngine.shared.phase
            let status = AssistantEngine.shared.status

            let stateTitle: String
            let tapTitle: String
            switch phase {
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

            self.installRootTemplate(
                stateTitle: stateTitle,
                tapTitle: tapTitle,
                status: status
            )
        }
    }

    private func installRootTemplate(
        stateTitle: String,
        tapTitle: String,
        status: String
    ) {
        let install = { [weak self] in
            guard let self, let interfaceController = self.interfaceController else {
                return
            }

            let rootKey = stateTitle + "|" + tapTitle + "|" + status
            guard rootKey != self.lastRootKey else { return }
            self.lastRootKey = rootKey

            let statusItem = CPListItem(text: stateTitle, detailText: status)
            statusItem.handler = { _, completion in
                Task { @MainActor in
                    AssistantEngine.shared.toggle()
                }
                completion()
            }

            let tapItem = CPListItem(
                text: tapTitle,
                detailText: tapTitle == "Tap to Speak"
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
            let listTemplate = CPListTemplate(
                title: "CarAssist",
                sections: [section]
            )
            DiagnosticsLog.log("setRootTemplate called")
            interfaceController.setRootTemplate(
                listTemplate,
                animated: false
            ) { success, error in
                DiagnosticsLog.log(
                    "setRootTemplate completion success=\(success) error=\(error?.localizedDescription ?? "none")"
                )
            }
        }

        if Thread.isMainThread {
            install()
        } else {
            DispatchQueue.main.async(execute: install)
        }
    }
}
