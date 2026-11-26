import AppKit
import SwiftUI

enum SceneID {
    static let main = "main"
    static let log = "log"
}

@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let log: LogStore
    let profiles: ProfileStore
    let routeGroups: RouteGroupStore
    let controller: VPNController

    private init() {
        log = LogStore()
        profiles = ProfileStore()
        routeGroups = RouteGroupStore()
        controller = VPNController(profiles: profiles, routeGroups: routeGroups, log: log)
    }

    static func applyDockPolicy() {
        let hasOpenWindow = NSApp.windows.contains { window in
            window.styleMask.contains(.titled) && (window.isVisible || window.isMiniaturized)
        }
        let policy: NSApplication.ActivationPolicy = AppSettings.showDockIcon && hasOpenWindow ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .regular {
            NSApp.activate()
        }
    }
}

@main
struct SplitConnectApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        AppSettings.register()
    }

    private var environment: AppEnvironment { AppEnvironment.shared }

    var body: some Scene {
        Window("SplitConnect", id: SceneID.main) {
            MainWindowView()
                .environment(environment.controller)
                .environment(environment.profiles)
                .environment(environment.routeGroups)
                .environment(environment.log)
        }
        .defaultLaunchBehavior(AppSettings.startHidden ? .suppressed : .presented)
        .defaultSize(width: 860, height: 560)
        .commands { SplitConnectCommands() }

        Window("Log", id: SceneID.log) {
            LogWindowView()
                .environment(environment.controller)
                .environment(environment.log)
        }
        .defaultSize(width: 900, height: 500)

        MenuBarExtra {
            MenuBarMenu()
                .environment(environment.controller)
                .environment(environment.profiles)
        } label: {
            MenuBarLabel()
                .environment(environment.controller)
        }

        Settings {
            SettingsView()
                .environment(environment.controller)
                .environment(environment.routeGroups)
                .environment(environment.log)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var environment: AppEnvironment { AppEnvironment.shared }

    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = openconnect_init_ssl()
        OpenConnect.installLogHandler()
        let showsWindowAtLaunch = AppSettings.showDockIcon && !AppSettings.startHidden
        NSApp.setActivationPolicy(showsWindowAtLaunch ? .regular : .accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let windowEvents: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification,
        ]
        for name in windowEvents {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in AppEnvironment.applyDockPolicy() }
            }
        }
        Notifier.requestAuthorization()
        let profileName = Self.profileNameFromArguments()
        Task { await environment.controller.start(autoConnectProfileName: profileName) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard environment.controller.phase != .idle else { return .terminateNow }
        Task {
            await environment.controller.prepareForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(handle)
    }

    private func handle(_ url: URL) {
        guard url.scheme == "splitconnect" else { return }
        let controller = environment.controller
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let name = components?.queryItems?.first { $0.name == "profile" }?.value
            ?? url.pathComponents.dropFirst().first?.removingPercentEncoding
        switch url.host {
        case "connect", "toggle":
            guard let name, let profile = environment.profiles.profile(named: name) else {
                controller.lastError = String(localized: "Profile “\(name ?? "")” not found")
                return
            }
            if url.host == "toggle" {
                controller.toggle(profile.id)
            } else {
                controller.connect(profile.id)
            }
        case "disconnect":
            controller.disconnect()
        case "quit":
            NSApp.terminate(nil)
        default:
            break
        }
    }

    private static func profileNameFromArguments() -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(where: { $0 == "-s" || $0 == "--server" }), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }
}
