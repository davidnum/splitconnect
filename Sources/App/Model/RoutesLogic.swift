import Foundation

struct RouteTableRow: Identifiable, Equatable {
    let id: Int
    let network: String
    let parsed: IPv4Network?
    let isBypass: Bool
    let reason: String

    var routeTitle: String {
        isBypass ? String(localized: "Bypass") : String(localized: "Tunnel")
    }
}

struct RouteGetResult: Equatable, Sendable {
    var interface: String?
    var gateway: String?
}

struct AddressCheckResult: Identifiable, Equatable {
    let id = UUID()
    let address: String
    let verdict: String
    let reason: String
}

enum RoutesLogic {
    static func summary(for info: TunnelInfo) -> String {
        let tunnel = info.routes.filter { $0.kind == .tunnel }.count
        let bypass = info.routes.count - tunnel + info.bypassHosts.filter(\.active).count
        return String(localized: "\(tunnel) via tunnel · \(bypass) bypass")
    }

    static func rows(
        info: TunnelInfo,
        domainsByAddress: [String: [String]],
        groups: [RouteGroup],
        extraNetworks: [String]
    ) -> [RouteTableRow] {
        let groupNetworks = groups.map { group in
            (name: group.name, networks: group.networks.compactMap(IPv4Network.parseNetwork))
        }
        let extra = extraNetworks.compactMap(IPv4Network.parseNetwork)
        var rows: [RouteTableRow] = []

        for route in info.routes {
            let parsed = IPv4Network.parseNetwork(route.network)
            let reason: String
            switch route.kind {
            case .tunnel:
                reason = String(localized: "Pushed by the server")
            case .bypassLocal:
                reason = String(localized: "Local network of this Mac")
            case .bypassExcluded:
                var parts: [String] = []
                if let parsed {
                    parts = groupNetworks.filter { $0.networks.contains { $0.contains(parsed) } }.map(\.name)
                    if extra.contains(where: { $0.contains(parsed) }) {
                        parts.append(String(localized: "Extra networks for this profile"))
                    }
                }
                reason = parts.isEmpty ? String(localized: "Extra networks for this profile") : parts.joined(separator: ", ")
            }
            rows.append(RouteTableRow(
                id: rows.count,
                network: route.network,
                parsed: parsed,
                isBypass: route.kind != .tunnel,
                reason: reason
            ))
        }

        for host in info.bypassHosts {
            let domains = (domainsByAddress[host.address] ?? []).joined(separator: ", ")
            var reason = domains.isEmpty ? String(localized: "Domain") : String(localized: "Domain") + " " + domains
            if !host.active, let error = host.error, !error.isEmpty {
                reason += " (\(error))"
            }
            rows.append(RouteTableRow(
                id: rows.count,
                network: "\(host.address)/32",
                parsed: IPv4Network.parseNetwork("\(host.address)/32"),
                isBypass: host.active,
                reason: reason
            ))
        }
        return rows
    }

    static func matches(_ row: RouteTableRow, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            || row.network.localizedCaseInsensitiveContains(trimmed)
            || row.reason.localizedCaseInsensitiveContains(trimmed)
    }

    static func longestMatch(address: UInt32, in rows: [RouteTableRow]) -> RouteTableRow? {
        let host = IPv4Network(address: address, mask: .max)
        var best: RouteTableRow?
        for row in rows {
            guard let network = row.parsed, network.contains(host) else { continue }
            if best == nil || network.prefixLength > (best?.parsed?.prefixLength ?? -1) {
                best = row
            }
        }
        return best
    }

    static func parseRouteGet(_ output: String) -> RouteGetResult {
        var result = RouteGetResult()
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("interface:") {
                result.interface = trimmed.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces).nilIfBlank
            } else if trimmed.hasPrefix("gateway:") {
                result.gateway = trimmed.dropFirst("gateway:".count).trimmingCharacters(in: .whitespaces).nilIfBlank
            }
        }
        return result
    }

    static func isValidHostname(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 253 else { return false }
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }) else { return false }
        guard !text.hasPrefix("."), !text.hasPrefix("-"), !text.contains("..") else { return false }
        return text.contains(where: \.isLetter)
    }

    static func verdict(for result: RouteGetResult, tunnelInterface: String?) -> String {
        guard let interface = result.interface else {
            return String(localized: "Route not found")
        }
        if let tunnelInterface, interface == tunnelInterface {
            return String(localized: "Through the tunnel (\(interface))")
        }
        if let gateway = result.gateway {
            return String(localized: "Bypasses the tunnel (via \(interface), gateway \(gateway))")
        }
        return String(localized: "Bypasses the tunnel (via \(interface))")
    }

    static func tsv(_ rows: [RouteTableRow]) -> String {
        rows.map { "\($0.network)\t\($0.routeTitle)\t\($0.reason)" }.joined(separator: "\n")
    }

    static func runRouteGet(address: String) -> RouteGetResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/route")
        process.arguments = ["-n", "get", address]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return parseRouteGet(String(decoding: data, as: UTF8.self))
    }
}
