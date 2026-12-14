import Foundation

struct SystemRoute: Equatable {
    let network: IPv4Network
    let gateway: String
    let interface: String

    var gatewayAddress: String? {
        IPv4Network.parseAddress(gateway) != nil ? gateway : nil
    }
}

enum BypassDecision: Equatable {
    case notNeeded
    case via(SystemRoute)
    case noPath
}

enum SystemRouteTable {
    static func parse(_ text: String) -> [SystemRoute] {
        text.split(separator: "\n").compactMap { line in
            let columns = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard columns.count >= 4 else { return nil }
            let flags = columns[2]
            guard flags.contains("U"), !flags.contains("H"), !flags.contains("I"),
                  let network = parseDestination(columns[0])
            else { return nil }
            return SystemRoute(network: network, gateway: columns[1], interface: columns[3])
        }
    }

    static func parseDestination(_ text: String) -> IPv4Network? {
        if text == "default" { return IPv4Network(address: 0, mask: 0) }
        let pieces = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(pieces.count) else { return nil }
        let octets = pieces[0].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(octets.count) else { return nil }
        let padded = (octets.map(String.init) + Array(repeating: "0", count: 4 - octets.count)).joined(separator: ".")
        guard let address = IPv4Network.parseAddress(padded) else { return nil }
        if pieces.count == 2 {
            guard !pieces[1].isEmpty, pieces[1].allSatisfy({ ("0"..."9").contains($0) }), let length = Int(pieces[1]) else { return nil }
            return IPv4Network(address: address, prefixLength: length)
        }
        return IPv4Network(address: address, prefixLength: octets.count * 8)
    }

    static func bestRoute(for address: UInt32, in routes: [SystemRoute], excludingInterface excluded: String? = nil) -> SystemRoute? {
        let host = IPv4Network(address: address, mask: UInt32.max)
        return routes
            .filter { $0.interface != excluded && $0.network.contains(host) }
            .max { $0.network.prefixLength < $1.network.prefixLength }
    }

    static func decide(address: UInt32, routes: [SystemRoute], tunnelInterface: String) -> BypassDecision {
        guard let current = bestRoute(for: address, in: routes), current.interface == tunnelInterface else {
            return .notNeeded
        }
        guard let path = bestRoute(for: address, in: routes, excludingInterface: tunnelInterface) else {
            return .noPath
        }
        return .via(path)
    }
}
