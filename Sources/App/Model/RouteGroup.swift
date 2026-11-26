import Foundation

struct RouteGroup: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var networks: [String]

    static let cloudflare = RouteGroup(id: "cloudflare", name: "Cloudflare", networks: SplitRouteFilter.cloudflareNetworks)
    static let builtIn = [cloudflare] + hostingPresets

    var isBuiltIn: Bool { Self.builtIn.contains { $0.id == id } }
}

enum ExcludedRoutes {
    struct Parsed: Equatable {
        var networks: [String] = []
        var invalid: [String] = []
    }

    static func parse(_ text: String) -> Parsed {
        var parsed = Parsed()
        var seen = Set<String>()
        for token in text.split(whereSeparator: { $0.isWhitespace || $0.isNewline || $0 == "," }) {
            if let network = IPv4Network.parseNetwork(String(token))?.description {
                if seen.insert(network).inserted { parsed.networks.append(network) }
            } else {
                parsed.invalid.append(String(token))
            }
        }
        return parsed
    }

    static func resolve(groupIDs: [String], groups: [RouteGroup], extra: [String]) -> [String] {
        let selected = Set(groupIDs)
        var seen = Set<String>()
        return (groups.filter { selected.contains($0.id) }.flatMap(\.networks) + extra)
            .compactMap { IPv4Network.parseNetwork($0)?.description }
            .filter { seen.insert($0).inserted }
    }

    static func countLabel(_ count: Int, language: String = Bundle.main.preferredLocalizations.first ?? "en") -> String {
        guard language.hasPrefix("ru") else {
            return count == 1 ? "1 network" : "\(count) networks"
        }
        let mod10 = count % 10
        let mod100 = count % 100
        let word = (11...14).contains(mod100) ? "сетей" : mod10 == 1 ? "сеть" : (2...4).contains(mod10) ? "сети" : "сетей"
        return "\(count) \(word)"
    }
}

enum ExcludedRoutesError: LocalizedError {
    case tooMany(Int)

    var errorDescription: String? {
        switch self {
        case .tooMany(let count):
            String(localized: "Too many bypass networks: \(count), the limit is \(SplitRouteFilter.excludedLimit)")
        }
    }
}

extension VPNProfile {
    mutating func adoptBuiltInRouteGroups() {
        guard let routes = excludedRoutes, !routes.isEmpty else { return }
        var remaining = routes.compactMap { IPv4Network.parseNetwork($0)?.description }
        var groups = excludedRouteGroups ?? []
        for group in RouteGroup.builtIn where !group.networks.isEmpty && Set(remaining).isSuperset(of: group.networks) {
            remaining.removeAll { group.networks.contains($0) }
            if !groups.contains(group.id) { groups.append(group.id) }
        }
        guard groups != (excludedRouteGroups ?? []) else { return }
        excludedRoutes = remaining.isEmpty ? nil : remaining
        excludedRouteGroups = groups
    }
}
