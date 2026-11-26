import Foundation

struct RouteGroup: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var networks: [String]
    var domains: [String]? = nil

    static let cloudflare = RouteGroup(id: "cloudflare", name: "Cloudflare", networks: SplitRouteFilter.cloudflareNetworks)
    static let builtIn = [cloudflare] + hostingPresets

    var isBuiltIn: Bool { Self.builtIn.contains { $0.id == id } }

    var entries: [String] { networks + (domains ?? []) }

    var summary: String {
        let domainCount = domains?.count ?? 0
        guard domainCount > 0 else { return ExcludedRoutes.countLabel(networks.count) }
        guard !networks.isEmpty else { return ExcludedRoutes.domainCountLabel(domainCount) }
        return "\(ExcludedRoutes.countLabel(networks.count)), \(ExcludedRoutes.domainCountLabel(domainCount))"
    }
}

enum ExcludedRoutes {
    struct Parsed: Equatable {
        var networks: [String] = []
        var domains: [String] = []
        var invalid: [String] = []

        var entries: [String] { networks + domains }
    }

    static let domainLimit = 128

    static func parse(_ text: String) -> Parsed {
        var parsed = Parsed()
        var seen = Set<String>()
        for token in text.split(whereSeparator: { $0.isWhitespace || $0.isNewline || $0 == "," }) {
            let raw = String(token)
            if let network = IPv4Network.parseNetwork(raw)?.description {
                if seen.insert(network).inserted { parsed.networks.append(network) }
            } else if let domain = normalizedDomain(raw) {
                if seen.insert(domain).inserted { parsed.domains.append(domain) }
            } else {
                parsed.invalid.append(raw)
            }
        }
        return parsed
    }

    static func normalizedDomain(_ text: String) -> String? {
        var domain = text.lowercased()
        if domain.hasSuffix(".") { domain.removeLast() }
        guard (1...253).contains(domain.count), domain.allSatisfy({ $0.isASCII }) else { return nil }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let last = labels.last, last.first?.isLetter == true else { return nil }
        for label in labels {
            guard (1...63).contains(label.count),
                  label.first != "-", label.last != "-",
                  label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" })
            else { return nil }
        }
        return domain
    }

    static func resolveDomains(groupIDs: [String], groups: [RouteGroup], extra: [String]) -> [String] {
        let selected = Set(groupIDs)
        var seen = Set<String>()
        return (groups.filter { selected.contains($0.id) }.flatMap { $0.domains ?? [] } + extra)
            .compactMap(normalizedDomain)
            .filter { seen.insert($0).inserted }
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

    static func domainCountLabel(_ count: Int, language: String = Bundle.main.preferredLocalizations.first ?? "en") -> String {
        guard language.hasPrefix("ru") else {
            return count == 1 ? "1 domain" : "\(count) domains"
        }
        let mod10 = count % 10
        let mod100 = count % 100
        let word = (11...14).contains(mod100) ? "доменов" : mod10 == 1 ? "домен" : (2...4).contains(mod10) ? "домена" : "доменов"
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
