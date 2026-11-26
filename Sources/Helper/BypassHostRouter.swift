import Foundation

final class BypassHostRouter {
    private struct Path {
        let gateway: String?
        let interface: String?
    }

    private struct Output {
        let status: Int32
        let text: String
    }

    private static let routeTool = "/sbin/route"

    private var tunnelInterface: String
    private var vpnGateway: String
    private let log: (String) -> Void
    private var installed: Set<String> = []
    private var requested: [String] = []

    init(tunnelInterface: String, vpnGateway: String, log: @escaping (String) -> Void) {
        self.tunnelInterface = tunnelInterface
        self.vpnGateway = vpnGateway
        self.log = log
    }

    func updateTunnel(interface: String, vpnGateway: String) {
        tunnelInterface = interface
        self.vpnGateway = vpnGateway
    }

    func apply(_ addresses: [String]) -> [BypassHostRoute] {
        let wanted = Self.normalized(addresses)
        requested = wanted
        let wantedSet = Set(wanted)

        for address in installed.subtracting(wantedSet).sorted() {
            deleteRoute(address)
            installed.remove(address)
        }

        let path = underlyingPath()
        return wanted.map { address in
            if installed.contains(address) {
                let current = lookup(address)
                if let path, current.destination == address, Self.matches(current, path) {
                    return BypassHostRoute(address: address, active: true, error: nil)
                }
                if current.destination == address {
                    deleteRoute(address)
                }
                installed.remove(address)
            }
            guard let path else {
                return BypassHostRoute(address: address, active: false, error: "underlying route not found")
            }
            if let error = install(address, path: path) {
                return BypassHostRoute(address: address, active: false, error: error)
            }
            installed.insert(address)
            return BypassHostRoute(address: address, active: true, error: nil)
        }
    }

    func reapply() -> [BypassHostRoute] {
        let addresses = requested
        removeAll()
        return apply(addresses)
    }

    func removeAll() {
        for address in installed.sorted() {
            deleteRoute(address)
        }
        installed.removeAll()
    }

    private static func normalized(_ addresses: [String]) -> [String] {
        var seen: Set<UInt32> = []
        var values: [UInt32] = []
        for address in addresses {
            guard let value = IPv4Network.parseAddress(address), seen.insert(value).inserted else { continue }
            values.append(value)
        }
        return values.sorted().map(IPv4Network.format)
    }

    private func install(_ address: String, path: Path) -> String? {
        guard IPv4Network.parseAddress(address) != nil else { return "invalid address" }
        let current = lookup(address)
        if current.destination == address {
            if current.interface == tunnelInterface {
                deleteRoute(address)
            } else if Self.matches(current, path) {
                return nil
            } else {
                return "conflicting route exists"
            }
        }
        let target = Self.target(path)
        guard !target.isEmpty else { return "underlying route not found" }
        let added = run(["-n", "add", "-host", address] + target)
        if added.status == 0 { return nil }
        let changed = run(["-n", "change", "-host", address] + target)
        if changed.status == 0 { return nil }
        let reason = Self.shortReason(added.text)
        log("Could not add bypass route for \(address): \(reason)")
        return reason
    }

    private func deleteRoute(_ address: String) {
        guard IPv4Network.parseAddress(address) != nil else { return }
        let result = run(["-n", "delete", "-host", address])
        if result.status != 0 {
            log("Could not remove bypass route for \(address): \(Self.shortReason(result.text))")
        }
    }

    private func underlyingPath() -> Path? {
        if let path = path(to: "default") { return path }
        guard IPv4Network.parseAddress(vpnGateway) != nil else { return nil }
        return path(to: vpnGateway)
    }

    private func path(to destination: String) -> Path? {
        let info = fields(run(["-n", "get", destination]))
        guard let interface = info["interface"], !interface.isEmpty, interface != tunnelInterface else { return nil }
        let gateway = info["gateway"].flatMap { IPv4Network.parseAddress($0) != nil ? $0 : nil }
        return Path(gateway: gateway, interface: interface)
    }

    private func lookup(_ address: String) -> (destination: String?, gateway: String?, interface: String?) {
        let info = fields(run(["-n", "get", address]))
        return (info["destination"], info["gateway"], info["interface"])
    }

    private static func matches(_ route: (destination: String?, gateway: String?, interface: String?), _ path: Path) -> Bool {
        guard route.interface != nil, route.interface == path.interface else { return false }
        if let gateway = path.gateway { return route.gateway == gateway }
        return true
    }

    private static func target(_ path: Path) -> [String] {
        if let gateway = path.gateway { return [gateway] }
        if let interface = path.interface { return ["-interface", interface] }
        return []
    }

    private func fields(_ output: Output) -> [String: String] {
        guard output.status == 0 else { return [:] }
        var result: [String: String] = [:]
        for line in output.text.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if result[key] == nil { result[key] = value }
        }
        return result
    }

    private static func shortReason(_ text: String) -> String {
        let line = text.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        return line.isEmpty ? "route command failed" : line
    }

    private func run(_ arguments: [String]) -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.routeTool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return Output(status: -1, text: error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, text: String(decoding: data, as: UTF8.self))
    }
}
