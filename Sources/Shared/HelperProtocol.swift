import Foundation

enum HelperConstants {
    static let label = "io.github.davidnum.splitconnect.helper"
    static let machServiceName = label
    static let executableName = "SplitConnectHelper"
    static let installDirectory = "/Library/PrivilegedHelperTools/\(label)"
    static let installedExecutablePath = "\(installDirectory)/\(executableName)"
    static let clientRequirementPath = "\(installDirectory)/client-requirement"
    static let vpncScriptPath = "\(installDirectory)/vpnc-script"
    static let vpncScriptArgument = "--vpnc-script"
    static let vpncScriptCommand = "\(installedExecutablePath) \(vpncScriptArgument)"
    static let launchdPlistPath = "/Library/LaunchDaemons/\(label).plist"
    static let protocolVersion = 2
}

@objc(SCHelperProtocol)
protocol HelperProtocol {
    func ping(reply: @escaping (Int) -> Void)
    func startTunnel(_ request: Data, reply: @escaping (String?) -> Void)
    func stopTunnel(reply: @escaping () -> Void)
    func reconnectTunnel()
    func currentStatus(reply: @escaping (Data) -> Void)
    func requestStats()
    func updateBypassHosts(_ request: Data, reply: @escaping (String?) -> Void)
}

@objc(SCHelperClientProtocol)
protocol HelperClientProtocol {
    func helperEvent(_ event: Data)
}
