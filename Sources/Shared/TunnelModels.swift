import Foundation

struct TunnelRequest: Codable, Sendable {
    var sessionID: UUID
    var profileID: UUID
    var profileName: String
    var protocolName: String
    var connectURL: String
    var cookie: String
    var serverCertHash: String
    var reportedOS: String
    var reconnectTimeout: Int
    var dtlsAttemptPeriod: Int
    var disableDTLS: Bool
    var proxy: String?
    var caCertPEM: String?
    var clientCertPath: String?
    var clientKeyPath: String?
    var verboseLogging: Bool
    var excludedRoutes: [String]?
}

enum TunnelPhase: String, Codable, Sendable {
    case idle
    case connecting
    case connected
    case disconnecting
}

struct TunnelInfo: Codable, Equatable, Sendable {
    var interfaceName: String?
    var ipv4Address: String?
    var ipv4Netmask: String?
    var ipv6Address: String?
    var dnsServers: [String] = []
    var domain: String?
    var splitIncludeCount: Int = 0
    var splitDNSDomains: [String] = []
    var gateway: String?
    var cstpCipher: String?
    var dtlsCipher: String?
    var banner: String?
    var routes: [TunnelRoute] = []
    var bypassHosts: [BypassHostRoute] = []
}

enum TunnelRouteKind: String, Codable, Sendable {
    case tunnel
    case bypassExcluded
    case bypassLocal
}

struct TunnelRoute: Codable, Equatable, Sendable {
    var network: String
    var kind: TunnelRouteKind
}

struct BypassHostRoute: Codable, Equatable, Sendable {
    var address: String
    var active: Bool
    var error: String?
}

struct BypassHostsRequest: Codable, Sendable {
    static let limit = 512

    var sessionID: UUID
    var addresses: [String]

    func validate() throws {
        guard addresses.count <= Self.limit else { throw TunnelRequestError.invalid("addresses") }
        for address in addresses {
            guard let value = IPv4Network.parseAddress(address) else { throw TunnelRequestError.invalid("addresses") }
            let first = value >> 24
            guard first != 0, first != 127, first < 224 else { throw TunnelRequestError.invalid("addresses") }
        }
    }
}

struct TunnelStats: Codable, Equatable, Sendable {
    var rxBytes: UInt64 = 0
    var txBytes: UInt64 = 0
    var rxPackets: UInt64 = 0
    var txPackets: UInt64 = 0
}

struct TunnelStatus: Codable, Equatable, Sendable {
    var phase: TunnelPhase = .idle
    var sessionID: UUID?
    var profileID: UUID?
    var profileName: String?
    var connectedAt: Date?
    var info: TunnelInfo?
    var stats: TunnelStats?
    var lastError: String?
    var endedByUser = false
}

enum HelperEvent: Codable, Sendable {
    case status(TunnelStatus)
    case log(level: Int, message: String)
    case stats(TunnelStats)
}

enum TunnelRequestError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let field): "Invalid tunnel parameter: \(field)"
        }
    }
}

extension TunnelRequest {
    static let allowedProtocols: Set<String> = ["anyconnect", "nc", "gp", "pulse", "f5", "fortinet", "array"]
    static let allowedReportedOS: Set<String> = ["mac-intel", "linux", "linux-64", "win", "android", "apple-ios"]

    func validate() throws {
        guard Self.allowedProtocols.contains(protocolName) else { throw TunnelRequestError.invalid("protocol") }
        guard Self.allowedReportedOS.contains(reportedOS) else { throw TunnelRequestError.invalid("reportedOS") }
        guard let url = URL(string: connectURL), url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil
        else { throw TunnelRequestError.invalid("connectURL") }
        guard !cookie.isEmpty, cookie.utf8.count <= 16_384,
              !cookie.contains(where: { $0.isNewline || $0 == "\0" })
        else { throw TunnelRequestError.invalid("cookie") }
        let hashPattern = #"^(pin-sha256:[A-Za-z0-9+/]{43}=?|sha1:[0-9a-fA-F]{40}|sha256:[0-9a-fA-F]{64})$"#
        guard serverCertHash.range(of: hashPattern, options: .regularExpression) != nil
        else { throw TunnelRequestError.invalid("serverCertHash") }
        guard (0...86_400).contains(reconnectTimeout) else { throw TunnelRequestError.invalid("reconnectTimeout") }
        guard (0...3_600).contains(dtlsAttemptPeriod) else { throw TunnelRequestError.invalid("dtlsAttemptPeriod") }
        if let proxy {
            let proxyPattern = #"^(http|socks5)://[A-Za-z0-9._\-\[\]:]+/?$"#
            guard proxy.range(of: proxyPattern, options: .regularExpression) != nil
            else { throw TunnelRequestError.invalid("proxy") }
        }
        if let caCertPEM {
            guard caCertPEM.utf8.count <= 262_144, caCertPEM.contains("-----BEGIN CERTIFICATE-----")
            else { throw TunnelRequestError.invalid("caCertPEM") }
        }
        for path in [clientCertPath, clientKeyPath].compactMap({ $0 }) {
            let isPKCS11 = path.hasPrefix("pkcs11:")
            let isUserFile = path.hasPrefix("/Users/") && !path.contains("/../")
            guard isPKCS11 || isUserFile else { throw TunnelRequestError.invalid("clientCertificate") }
        }
        if let excludedRoutes {
            guard excludedRoutes.count <= SplitRouteFilter.excludedLimit,
                  excludedRoutes.allSatisfy({ IPv4Network.parseNetwork($0) != nil })
            else { throw TunnelRequestError.invalid("excludedRoutes") }
        }
    }

    var excludedNetworks: [IPv4Network] {
        (excludedRoutes ?? []).compactMap(IPv4Network.parseNetwork)
    }
}

extension HelperEvent {
    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    static func decode(_ data: Data) -> HelperEvent? {
        try? JSONDecoder().decode(HelperEvent.self, from: data)
    }
}
