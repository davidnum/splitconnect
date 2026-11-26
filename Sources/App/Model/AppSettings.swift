import Foundation

enum AppSettingsKey {
    static let startHidden = "startHidden"
    static let showDockIcon = "showDockIcon"
    static let disconnectOnQuit = "disconnectOnQuit"
    static let notificationsEnabled = "notificationsEnabled"
    static let verboseLogging = "verboseLogging"
    static let selectedProfileID = "selectedProfileID"
    static let settingsTab = "settingsTab"
}

enum SettingsTab: String {
    case general
    case log
    case networks
    case helper
    case about
}

enum AppSettings {
    static func register() {
        UserDefaults.standard.register(defaults: [
            AppSettingsKey.startHidden: false,
            AppSettingsKey.showDockIcon: true,
            AppSettingsKey.disconnectOnQuit: true,
            AppSettingsKey.notificationsEnabled: true,
            AppSettingsKey.verboseLogging: false,
        ])
    }

    static var startHidden: Bool { UserDefaults.standard.bool(forKey: AppSettingsKey.startHidden) }
    static var showDockIcon: Bool { UserDefaults.standard.bool(forKey: AppSettingsKey.showDockIcon) }
    static var disconnectOnQuit: Bool { UserDefaults.standard.bool(forKey: AppSettingsKey.disconnectOnQuit) }
    static var notificationsEnabled: Bool { UserDefaults.standard.bool(forKey: AppSettingsKey.notificationsEnabled) }
    static var verboseLogging: Bool { UserDefaults.standard.bool(forKey: AppSettingsKey.verboseLogging) }
}
