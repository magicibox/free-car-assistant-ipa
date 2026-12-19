import CarPlay
import UIKit

@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    /// Strong references: neither the interface controller nor the root
    /// template may be deallocated while the CarPlay scene is connected.
    private var interfaceController: CPInterfaceController?
    private var templateApplicationScene: CPTemplateApplicationScene?
    private var rootListTemplate: CPListTemplate?
    private var didInstallRootTemplate = false
    private var lastSectionKey = ""
    private var lastSectionUpdate = Date.distantPast
    private var pendingSectionUpdate: DispatchWorkItem?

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

    func sceneDidActivate(_ scene: UIScene) {
        let nowPlaying = CPNowPlayingTemplate.shared
        DiagnosticsLog.log(
            "sceneDidActivate role=\(scene.session.role.rawValue) nowPlayingTemplate=\(type(of: nowPlaying))"
        )
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        DiagnosticsLog.log("didConnect(interfaceController:)")
        handleConnect(templateApplicationScene, interfaceController)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController,
        to window: CPWindow
    ) {
        DiagnosticsLog.log("didConnect(interfaceController:to:)")
        handleConnect(templateApplicationScene, interfaceController)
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

    private func handleConnect(
        _ templateApplicationScene: CPTemplateApplicationScene,
        _ interfaceController: CPInterfaceController
    ) {
        if self.interfaceController === interfaceController {
            return
        }
        self.templateApplicationScene = templateApplicationScene
        self.interfaceController = interfaceController
        didInstallRootTemplate = false
        rootListTemplate = nil
        lastSectionKey = ""

        // Install the root template exactly once, synchronously on the
        // main thread, before any audio session work.
        installRootTemplateOnce(
            stateTitle: "Ready",
            tapTitle: "Tap to Speak",
            status: "Ready"
        )

        // Diagnostic snapshot shortly after connect.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, let controller = self.interfaceController else { return }
            let rootClass = String(describing: type(of: controller.rootTemplate))
            DiagnosticsLog.log(
                "templates.count=\(controller.templates.count) rootTemplate=\(rootClass)"
            )
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let scene = self?.templateApplicationScene else { return }
            DiagnosticsLog.log(
                "scene activationState=\(scene.activationState.rawValue)"
            )
        }

        Task { @MainActor in
            AssistantEngine.shared.onStatusChange = { [weak self] in
                self?.refresh()
            }
        }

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
        pendingSectionUpdate?.cancel()
        pendingSectionUpdate = nil
        self.interfaceController = nil
        self.templateApplicationScene = nil
        rootListTemplate = nil
        didInstallRootTemplate = false
        lastSectionKey = ""
        Task { @MainActor in
            AssistantEngine.shared.onStatusChange = nil
            AssistantEngine.shared.stopAll()
        }
    }

    // MARK: - Root template (installed once) and section updates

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

            self.updateSectionsThrottled(
                stateTitle: stateTitle,
                tapTitle: tapTitle,
                status: status
            )
        }
    }

    private func installRootTemplateOnce(
        stateTitle: String,
        tapTitle: String,
        status: String
    ) {
        let install = { [weak self] in
            guard let self,
                  let interfaceController = self.interfaceController,
                  !self.didInstallRootTemplate else {
                return
            }
            self.didInstallRootTemplate = true

            let section = self.makeSection(
                stateTitle: stateTitle,
                tapTitle: tapTitle,
                status: status
            )
            self.lastSectionKey = stateTitle + "|" + tapTitle + "|" + status
            self.lastSectionUpdate = Date()

            let listTemplate = CPListTemplate(
                title: "CarAssist",
                sections: [section]
            )
            self.rootListTemplate = listTemplate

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

    /// State updates never call setRootTemplate again; they only replace
    /// the sections of the existing root template, at most every 0.25s.
    private func updateSectionsThrottled(
        stateTitle: String,
        tapTitle: String,
        status: String
    ) {
        let key = stateTitle + "|" + tapTitle + "|" + status
        guard key != lastSectionKey else { return }

        let elapsed = Date().timeIntervalSince(lastSectionUpdate)
        if elapsed < 0.25 {
            pendingSectionUpdate?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.updateSectionsThrottled(
                    stateTitle: stateTitle,
                    tapTitle: tapTitle,
                    status: status
                )
            }
            pendingSectionUpdate = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + (0.25 - elapsed),
                execute: work
            )
            return
        }

        lastSectionKey = key
        lastSectionUpdate = Date()

        let update = { [weak self] in
            guard let self, let rootListTemplate = self.rootListTemplate else {
                return
            }
            let section = self.makeSection(
                stateTitle: stateTitle,
                tapTitle: tapTitle,
                status: status
            )
            rootListTemplate.updateSections([section])
        }

        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }

    private func makeSection(
        stateTitle: String,
        tapTitle: String,
        status: String
    ) -> CPListSection {
        let statusItem = CPListItem(
            text: ascii(stateTitle),
            detailText: ascii(status)
        )
        statusItem.handler = { [weak self] _, completion in
            _ = self
            Task { @MainActor in
                AssistantEngine.shared.toggle()
            }
            completion()
        }

        let tapItem = CPListItem(
            text: ascii(tapTitle),
            detailText: tapTitle == "Tap to Speak"
                ? "Start hands-free listening"
                : "Tap to interrupt this turn"
        )
        tapItem.handler = { [weak self] _, completion in
            _ = self
            Task { @MainActor in
                AssistantEngine.shared.toggle()
            }
            completion()
        }

        return CPListSection(items: [statusItem, tapItem])
    }

    /// Plain ASCII only for CarPlay row text.
    private func ascii(_ text: String) -> String {
        let replaced = text
            .replacingOccurrences(of: "…", with: "...")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "–", with: "-")
        return String(replaced.unicodeScalars.filter { $0.isASCII })
    }
}
