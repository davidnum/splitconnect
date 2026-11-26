import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @AppStorage(AppSettingsKey.settingsTab) private var tab = SettingsTab.general.rawValue

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsTab()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general.rawValue)
            LogSettingsTab()
                .tabItem { Label("Log", systemImage: "doc.text") }
                .tag(SettingsTab.log.rawValue)
            RouteGroupsSettingsTab()
                .tabItem { Label("Networks", systemImage: "point.3.connected.trianglepath.dotted") }
                .tag(SettingsTab.networks.rawValue)
            HelperSettingsTab()
                .tabItem { Label("Helper", systemImage: "gearshape.2") }
                .tag(SettingsTab.helper.rawValue)
            AboutTab()
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(SettingsTab.about.rawValue)
        }
        .frame(width: 520, height: 420)
    }
}

private struct GeneralSettingsTab: View {
    @AppStorage(AppSettingsKey.showDockIcon) private var showDockIcon = true
    @AppStorage(AppSettingsKey.startHidden) private var startHidden = false
    @AppStorage(AppSettingsKey.disconnectOnQuit) private var disconnectOnQuit = true
    @AppStorage(AppSettingsKey.notificationsEnabled) private var notificationsEnabled = true
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?
    @State private var language = AppLanguage.current
    @State private var launchedLanguage = AppLanguage.current

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $language) {
                    Text("System").tag("")
                    Text(verbatim: "English").tag("en")
                    Text(verbatim: "Русский").tag("ru")
                }
                if language != launchedLanguage {
                    HStack {
                        Text("SplitConnect needs to restart to switch the language.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Restart Now") { AppLanguage.relaunch() }
                    }
                }
            }
            Section {
                Toggle("Show Dock icon while a window is open", isOn: $showDockIcon)
                Toggle("Start minimized to the menu bar", isOn: $startHidden)
                Toggle("Open at login", isOn: Binding(
                    get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                    set: { setLaunchAtLogin($0) }
                ))
                if loginStatus == .requiresApproval {
                    HStack {
                        Text("Approval required in System Settings")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    }
                }
                if let loginError {
                    Label(loginError, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }
            Section {
                Toggle("Disconnect VPN on quit", isOn: $disconnectOnQuit)
                Toggle("Notifications", isOn: $notificationsEnabled)
            }
        }
        .formStyle(.grouped)
        .onChange(of: showDockIcon) {
            AppEnvironment.applyDockPolicy()
            NSApp.activate()
        }
        .onChange(of: notificationsEnabled) { _, enabled in
            if enabled { Notifier.requestAuthorization() }
        }
        .onChange(of: language) { _, code in
            AppLanguage.set(code)
        }
        .onAppear {
            loginStatus = SMAppService.mainApp.status
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginError = error.localizedDescription
        }
        loginStatus = SMAppService.mainApp.status
    }
}

private struct LogSettingsTab: View {
    @Environment(LogStore.self) private var log
    @AppStorage(AppSettingsKey.verboseLogging) private var verboseLogging = false

    var body: some View {
        Form {
            Section {
                Toggle("Verbose logging", isOn: $verboseLogging)
            } footer: {
                Text("Records libopenconnect debug messages. Applies to new connections.")
            }
            Section {
                LabeledContent("Log folder") {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([log.logDirectory])
                    }
                }
                Text((log.logDirectory.path as NSString).abbreviatingWithTildeInPath)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .onChange(of: verboseLogging) { _, verbose in
            log.minimumLevel = verbose ? .debug : .info
        }
    }
}

private struct HelperSettingsTab: View {
    @Environment(VPNController.self) private var controller

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    Label(statusTitle, systemImage: statusSymbol)
                        .foregroundStyle(statusColor)
                }
                LabeledContent("Location") {
                    Text(HelperConstants.installDirectory)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
            } footer: {
                Text("The helper creates the VPN tunnel. It runs as root via launchd and accepts commands only from the app with this signature. Installing and uninstalling require an administrator password.")
            }
            Section {
                HStack {
                    if controller.isInstallingHelper {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                    Button("Uninstall", role: .destructive) {
                        Task { await controller.uninstallHelper() }
                    }
                    .disabled(controller.isInstallingHelper || controller.helperState == .notInstalled)
                    Button(controller.helperState == .notInstalled ? String(localized: "Install") : String(localized: "Reinstall")) {
                        Task { await controller.installHelper() }
                    }
                    .disabled(controller.isInstallingHelper)
                }
                if let error = controller.lastError {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            controller.refreshHelperState()
        }
    }

    private var statusTitle: String {
        switch controller.helperState {
        case .installed: String(localized: "Installed")
        case .outdated: String(localized: "Needs update")
        case .notInstalled: String(localized: "Not installed")
        }
    }

    private var statusSymbol: String {
        switch controller.helperState {
        case .installed: "checkmark.circle.fill"
        case .outdated: "exclamationmark.triangle.fill"
        case .notInstalled: "xmark.circle.fill"
        }
    }

    private var statusColor: Color {
        switch controller.helperState {
        case .installed: .green
        case .outdated: .orange
        case .notInstalled: .red
        }
    }
}

private struct AboutTab: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 80, height: 80)
            Text("SplitConnect")
                .font(.title.bold())
            Text("OpenConnect VPN client for macOS")
                .foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Version").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(Bundle.main.appVersion)
                }
                GridRow {
                    Text("libopenconnect").foregroundStyle(.secondary)
                    Text(OpenConnect.libraryVersion)
                }
            }
            .textSelection(.enabled)
            Link("OpenConnect website", destination: URL(string: "https://www.infradead.org/openconnect/")!)
        }
        .padding(30)
        .frame(maxWidth: .infinity)
    }
}

private enum AppLanguage {
    private static let key = "AppleLanguages"

    static var current: String {
        guard let domain = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: domain)?[key] as? [String],
              let first = languages.first
        else { return "" }
        if first.hasPrefix("ru") { return "ru" }
        if first.hasPrefix("en") { return "en" }
        return ""
    }

    static func set(_ code: String) {
        if code.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set([code], forKey: key)
        }
    }

    static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }
}
