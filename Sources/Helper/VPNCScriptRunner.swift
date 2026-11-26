import Darwin
import Foundation

enum VPNCScriptRunner {
    static func run() -> Never {
        let environment = ProcessInfo.processInfo.environment
        let localNetworks = SplitRouteFilter.localNetworks(excluding: environment["TUNDEV"])
        let excludedNetworks = SplitRouteFilter.excludedNetworks(arguments: CommandLine.arguments)
        let result = SplitRouteFilter.filter(environment: environment, localNetworks: localNetworks, excludedNetworks: excludedNetworks)
        for network in result.dropped {
            let message = excludedNetworks.contains(where: { $0.contains(network) })
                ? "SplitConnect: route \(network) is excluded in the profile; not sending it into the tunnel\n"
                : "SplitConnect: route \(network) matches the local network; not sending it into the tunnel\n"
            FileHandle.standardError.write(Data(message.utf8))
        }

        let path = HelperConstants.vpncScriptPath
        let arguments: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
        let variables: [UnsafeMutablePointer<CChar>?] = result.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        execve(path, arguments, variables)
        perror("SplitConnect: execve vpnc-script")
        exit(127)
    }
}
