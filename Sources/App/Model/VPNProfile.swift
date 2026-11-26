import Foundation

enum TokenMode: String, Codable, CaseIterable, Identifiable {
    case none
    case totp
    case hotp
    case stoken

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: String(localized: "None")
        case .totp: "TOTP (RFC 6238)"
        case .hotp: "HOTP (RFC 4226)"
        case .stoken: "RSA SecurID"
        }
    }
}

struct VPNProtocolOption: Identifiable, Hashable {
    let name: String
    let title: String
    var id: String { name }

    static let all: [VPNProtocolOption] = [
        .init(name: "anyconnect", title: "Cisco AnyConnect / ocserv"),
        .init(name: "gp", title: "Palo Alto GlobalProtect"),
        .init(name: "nc", title: "Juniper Network Connect"),
        .init(name: "pulse", title: "Pulse Connect Secure"),
        .init(name: "f5", title: "F5 BIG-IP"),
        .init(name: "fortinet", title: "Fortinet FortiGate"),
        .init(name: "array", title: "Array Networks"),
    ]

    static func title(for name: String) -> String {
        all.first { $0.name == name }?.title ?? name
    }
}

struct VPNProfile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var gateway: String
    var protocolName = "anyconnect"
    var username = ""
    var groupName = ""
    var savePassword = true
    var batchMode = true
    var caCertPEM: String?
    var caCertFileName: String?
    var serverCertHash: String?
    var clientCertPath: String?
    var clientKeyPath: String?
    var tokenMode: TokenMode = .none
    var reconnectTimeout = 300
    var dtlsAttemptPeriod = 25
    var disableUDP = false
    var useSystemProxy = false
    var minimizeOnConnect = false
    var autoReconnect = true
    var connectOnLaunch = false
    var reportedOS = "mac-intel"
    var excludedRoutes: [String]?
    var excludedRouteGroups: [String]?
    var excludedDomains: [String]?

    init(name: String = "", gateway: String = "") {
        self.name = name
        self.gateway = gateway
    }

    var host: String {
        GatewayAddress.host(of: gateway) ?? gateway
    }
}

enum GatewayAddress {
    static func normalized(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        return trimmed.contains("://") ? trimmed : "https://\(trimmed)"
    }

    static func split(_ raw: String) -> (base: String, secret: String?) {
        let full = normalized(raw)
        guard var components = URLComponents(string: full) else { return (full, nil) }
        let query = components.percentEncodedQuery
        components.percentEncodedQuery = nil
        components.fragment = nil
        let base = components.string ?? full
        guard let query, !query.isEmpty else { return (base, nil) }
        return (base, query)
    }

    static func join(base: String, secret: String?) -> String {
        guard let secret, !secret.isEmpty else { return base }
        return "\(base)?\(secret)"
    }

    static func host(of raw: String) -> String? {
        URLComponents(string: normalized(raw))?.host
    }
}
