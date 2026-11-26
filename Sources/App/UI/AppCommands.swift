import AppKit
import SwiftUI

struct SplitConnectCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @AppStorage(AppSettingsKey.selectedProfileID) private var selectedIDString = ""

    private var controller: VPNController { AppEnvironment.shared.controller }

    private var selectedProfile: VPNProfile? {
        AppEnvironment.shared.profiles.profile(id: UUID(uuidString: selectedIDString))
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Profile") {
                UIRouter.shared.editorTarget = .new
                showMainWindow()
            }
            .keyboardShortcut("n")

            Button("Edit Profile") {
                guard let profile = selectedProfile else { return }
                UIRouter.shared.editorTarget = .edit(profile.id)
                showMainWindow()
            }
            .keyboardShortcut("e")
            .disabled(selectedProfile == nil)
        }

        CommandMenu("Connection") {
            Button(toggleTitle) {
                guard let profile = selectedProfile else { return }
                controller.toggle(profile.id)
            }
            .keyboardShortcut("k")
            .disabled(!canToggle)

            Divider()

            Button("Log") {
                openWindow(id: SceneID.log)
                NSApp.activate()
            }
            .keyboardShortcut("l")
        }
    }

    private var toggleTitle: String {
        guard let profile = selectedProfile else { return String(localized: "Connect") }
        switch controller.phase(for: profile.id) {
        case .idle: return String(localized: "Connect “\(profile.name)”")
        case .authenticating, .connecting: return String(localized: "Cancel Connection")
        case .connected, .disconnecting: return String(localized: "Disconnect “\(profile.name)”")
        }
    }

    private var canToggle: Bool {
        guard let profile = selectedProfile else { return false }
        switch controller.phase(for: profile.id) {
        case .idle: return !controller.isBusy
        case .disconnecting: return false
        case .authenticating, .connecting, .connected: return true
        }
    }

    private func showMainWindow() {
        openWindow(id: SceneID.main)
        NSApp.activate()
    }
}
