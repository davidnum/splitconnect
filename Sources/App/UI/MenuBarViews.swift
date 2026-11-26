import AppKit
import SwiftUI

struct MenuBarLabel: View {
    @Environment(VPNController.self) private var controller
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Image(systemName: controller.phase.symbolName)
            .symbolEffect(.pulse, isActive: controller.phase.isTransitioning)
            .accessibilityLabel("SplitConnect: \(controller.phase.title)")
            .onChange(of: controller.mainWindowRequest) {
                openWindow(id: SceneID.main)
                NSApp.activate()
            }
            .onChange(of: controller.hideWindowRequest) {
                dismissWindow(id: SceneID.main)
            }
    }
}

struct MenuBarMenu: View {
    @Environment(VPNController.self) private var controller
    @Environment(ProfileStore.self) private var profiles
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(statusLine)

        if controller.isBusy {
            Button("Disconnect") {
                controller.disconnect()
            }
            .disabled(controller.phase == .disconnecting)
        }

        Divider()

        Section("Connect") {
            if profiles.profiles.isEmpty {
                Text("No profiles")
            }
            ForEach(profiles.profiles) { profile in
                Toggle(profile.name, isOn: Binding(
                    get: { controller.activeProfileID == profile.id && controller.isBusy },
                    set: { _ in controller.toggle(profile.id) }
                ))
                .disabled(controller.isBusy && controller.activeProfileID != profile.id)
            }
        }

        Divider()

        Button("Open SplitConnect") {
            openWindow(id: SceneID.main)
            NSApp.activate()
        }
        Button("Log…") {
            openWindow(id: SceneID.log)
            NSApp.activate()
        }
        SettingsLink {
            Text("Settings…")
        }
        .keyboardShortcut(",")

        Divider()

        Button("Quit") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var statusLine: String {
        guard let profile = controller.activeProfile, controller.isBusy else {
            return controller.phase.title
        }
        var parts = [controller.phase.title, profile.name]
        if controller.phase == .connected, let address = controller.tunnelStatus.info?.ipv4Address ?? controller.tunnelStatus.info?.ipv6Address {
            parts.append(address)
        }
        return parts.joined(separator: " · ")
    }
}
