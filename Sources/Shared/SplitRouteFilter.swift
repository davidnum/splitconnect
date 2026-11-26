import Darwin
import Foundation

struct IPv4Network: Equatable, CustomStringConvertible {
    let address: UInt32
    let mask: UInt32

    init(address: UInt32, mask: UInt32) {
        self.address = address & mask
        self.mask = mask
    }

    init?(address: UInt32, prefixLength: Int) {
        guard (0...32).contains(prefixLength) else { return nil }
        self.init(address: address, mask: prefixLength == 0 ? 0 : UInt32.max << UInt32(32 - prefixLength))
    }

    var prefixLength: Int { mask.nonzeroBitCount }

    var description: String { "\(Self.format(address))/\(prefixLength)" }

    func contains(_ other: IPv4Network) -> Bool {
        other.mask & mask == mask && other.address & mask == address
    }

    static func parseAddress(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard (1...3).contains(part.count),
                  part.allSatisfy({ ("0"..."9").contains($0) }),
                  let octet = UInt32(part), octet <= 255
            else { return nil }
            value = value << 8 | octet
        }
        return value
    }

    static func parseMask(_ text: String) -> UInt32? {
        guard let mask = parseAddress(text) else { return nil }
        let inverted = ~mask
        return inverted & (inverted &+ 1) == 0 ? mask : nil
    }

    static func parseRoute(_ text: String) -> IPv4Network? {
        let pieces = text.split(separator: "/", maxSplits: 1).map(String.init)
        guard pieces.count == 2, let address = parseAddress(pieces[0]) else { return nil }
        if pieces[1].allSatisfy({ ("0"..."9").contains($0) }), let length = Int(pieces[1]) {
            return IPv4Network(address: address, prefixLength: length)
        }
        return parseMask(pieces[1]).map { IPv4Network(address: address, mask: $0) }
    }

    static func parseNetwork(_ text: String) -> IPv4Network? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("/") { return parseRoute(trimmed) }
        return parseAddress(trimmed).map { IPv4Network(address: $0, mask: .max) }
    }

    static func format(_ value: UInt32) -> String {
        "\(value >> 24).\(value >> 16 & 255).\(value >> 8 & 255).\(value & 255)"
    }
}

enum SplitRouteFilter {
    struct Result {
        var environment: [String: String]
        var dropped: [IPv4Network]
    }

    static let excludeArgument = "--exclude"
    static let excludedLimit = 2048

    static let cloudflareNetworks = [
        "173.245.48.0/20", "103.21.244.0/22", "103.22.200.0/22", "103.31.4.0/22",
        "141.101.64.0/18", "108.162.192.0/18", "190.93.240.0/20", "188.114.96.0/20",
        "197.234.240.0/22", "198.41.128.0/17", "162.158.0.0/15", "104.16.0.0/13",
        "104.24.0.0/14", "172.64.0.0/13", "131.0.72.0/22",
    ]

    private static let fields = ["ADDR", "MASK", "MASKLEN", "PROTOCOL", "SPORT", "DPORT"]
    private static let ignoredInterfacePrefixes = ["lo", "utun", "gif", "stf", "awdl", "llw", "anpi", "ipsec", "ppp"]

    static func scriptCommand(excluding networks: [IPv4Network]) -> String {
        guard !networks.isEmpty else { return HelperConstants.vpncScriptCommand }
        let list = networks.prefix(excludedLimit).map(\.description).joined(separator: ",")
        return "\(HelperConstants.vpncScriptCommand) \(excludeArgument) \(list)"
    }

    static func excludedNetworks(arguments: [String]) -> [IPv4Network] {
        guard let index = arguments.firstIndex(of: excludeArgument), arguments.indices.contains(index + 1) else { return [] }
        return arguments[index + 1].split(separator: ",").prefix(excludedLimit).compactMap { IPv4Network.parseRoute(String($0)) }
    }

    static func filter(environment: [String: String], localNetworks: [IPv4Network], excludedNetworks: [IPv4Network] = []) -> Result {
        let networks = localNetworks + excludedNetworks
        guard !networks.isEmpty,
              let count = environment["CISCO_SPLIT_INC"].flatMap({ Int($0) }),
              (1...100_000).contains(count)
        else { return Result(environment: environment, dropped: []) }

        var kept: [[String: String]] = []
        var dropped: [IPv4Network] = []
        for index in 0..<count {
            var entry: [String: String] = [:]
            for field in fields {
                entry[field] = environment["CISCO_SPLIT_INC_\(index)_\(field)"]
            }
            if let network = network(of: entry), networks.contains(where: { $0.contains(network) }) {
                dropped.append(network)
            } else {
                kept.append(entry)
            }
        }
        guard !dropped.isEmpty, !kept.isEmpty else { return Result(environment: environment, dropped: []) }

        var result = environment.filter { !$0.key.hasPrefix("CISCO_SPLIT_INC_") }
        result["CISCO_SPLIT_INC"] = String(kept.count)
        for (index, entry) in kept.enumerated() {
            for (field, value) in entry {
                result["CISCO_SPLIT_INC_\(index)_\(field)"] = value
            }
        }
        return Result(environment: result, dropped: dropped)
    }

    static func conflicts(routes: [String], localNetworks: [IPv4Network]) -> [IPv4Network] {
        routes.compactMap(IPv4Network.parseRoute).filter { route in
            localNetworks.contains { $0.contains(route) }
        }
    }

    static func localNetworks(excluding interface: String?) -> [IPv4Network] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }

        var networks: [IPv4Network] = []
        var cursor = head
        while let current = cursor {
            cursor = current.pointee.ifa_next
            let entry = current.pointee
            let name = String(cString: entry.ifa_name)
            guard entry.ifa_flags & UInt32(IFF_UP) != 0,
                  name != interface,
                  !ignoredInterfacePrefixes.contains(where: { name.hasPrefix($0) }),
                  let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let netmask = entry.ifa_netmask
            else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            guard mask != 0, mask != UInt32.max else { continue }
            networks.append(IPv4Network(address: ip, mask: mask))
        }
        return networks
    }

    private static func network(of entry: [String: String]) -> IPv4Network? {
        guard let address = entry["ADDR"].flatMap(IPv4Network.parseAddress) else { return nil }
        if let text = entry["MASKLEN"], text.allSatisfy({ ("0"..."9").contains($0) }), let length = Int(text) {
            return IPv4Network(address: address, prefixLength: length)
        }
        return entry["MASK"].flatMap(IPv4Network.parseMask).map { IPv4Network(address: address, mask: $0) }
    }
}
