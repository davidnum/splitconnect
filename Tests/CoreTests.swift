import XCTest

final class GatewayAddressTests: XCTestCase {
    func testSplitSeparatesQuerySecret() {
        let parts = GatewayAddress.split("vpn.example.com/?s3cr3t")
        XCTAssertEqual(parts.base, "https://vpn.example.com/")
        XCTAssertEqual(parts.secret, "s3cr3t")
    }

    func testSplitWithoutQuery() {
        let parts = GatewayAddress.split("https://vpn.example.com:8443/group")
        XCTAssertEqual(parts.base, "https://vpn.example.com:8443/group")
        XCTAssertNil(parts.secret)
    }

    func testJoinRoundTrip() {
        let original = "https://vpn.example.com/?a=1&b=2"
        let parts = GatewayAddress.split(original)
        XCTAssertEqual(GatewayAddress.join(base: parts.base, secret: parts.secret), original)
    }

    func testHost() {
        XCTAssertEqual(GatewayAddress.host(of: "vpn.example.com:443/x?y"), "vpn.example.com")
    }
}

final class RedactorTests: XCTestCase {
    func testHidesURLQuery() {
        let line = Redactor.redact("POST https://connect.example.com/?topsecret")
        XCTAssertFalse(line.contains("topsecret"))
        XCTAssertTrue(line.contains("https://connect.example.com/?<redacted>"))
    }

    func testHidesCookies() {
        XCTAssertFalse(Redactor.redact("Set-Cookie: webvpn=abc123; Secure").contains("abc123"))
        XCTAssertFalse(Redactor.redact("sending webvpn=abc123&x").contains("abc123"))
    }

    func testKeepsOrdinaryText() {
        XCTAssertEqual(Redactor.redact("CSTP connected. DPD 90"), "CSTP connected. DPD 90")
    }
}

final class TunnelRequestValidationTests: XCTestCase {
    private func makeRequest() -> TunnelRequest {
        TunnelRequest(
            sessionID: UUID(),
            profileID: UUID(),
            profileName: "test",
            protocolName: "anyconnect",
            connectURL: "https://vpn.example.com/",
            cookie: "ABCDEF0123456789",
            serverCertHash: "pin-sha256:igHc9ZD3CuRMmyte+ifHefLFQmViLu6YpgzhwYUkC+g=",
            reportedOS: "mac-intel",
            reconnectTimeout: 300,
            dtlsAttemptPeriod: 25,
            disableDTLS: true,
            proxy: nil,
            caCertPEM: nil,
            clientCertPath: nil,
            clientKeyPath: nil,
            verboseLogging: false
        )
    }

    func testValidRequestPasses() {
        XCTAssertNoThrow(try makeRequest().validate())
    }

    func testRejectsUnknownProtocol() {
        var request = makeRequest()
        request.protocolName = "--script=/tmp/x"
        XCTAssertThrowsError(try request.validate())
    }

    func testRejectsNonHTTPSURL() {
        var request = makeRequest()
        request.connectURL = "http://vpn.example.com/"
        XCTAssertThrowsError(try request.validate())
    }

    func testRejectsMultilineCookie() {
        var request = makeRequest()
        request.cookie = "abc\n--script=/tmp/x"
        XCTAssertThrowsError(try request.validate())
    }

    func testRejectsMalformedHash() {
        var request = makeRequest()
        request.serverCertHash = "pin-sha256:short"
        XCTAssertThrowsError(try request.validate())
    }

    func testAcceptsSHA1Hash() {
        var request = makeRequest()
        request.serverCertHash = "sha1:D09D6FAB7E9B452724A5E09799010889D50B161A"
        XCTAssertNoThrow(try request.validate())
    }

    func testProxyRules() {
        var request = makeRequest()
        request.proxy = "http://proxy.local:3128"
        XCTAssertNoThrow(try request.validate())
        request.proxy = "http://proxy.local:3128 --script=/tmp/x"
        XCTAssertThrowsError(try request.validate())
    }

    func testClientCertificatePathMustBeUserFileOrPKCS11() {
        var request = makeRequest()
        request.clientCertPath = "/etc/master.passwd"
        XCTAssertThrowsError(try request.validate())
        request.clientCertPath = "/Users/someone/../../etc/master.passwd"
        XCTAssertThrowsError(try request.validate())
        request.clientCertPath = "/Users/someone/cert.p12"
        XCTAssertNoThrow(try request.validate())
        request.clientCertPath = "pkcs11:token=x"
        XCTAssertNoThrow(try request.validate())
    }

    func testRejectsOutOfRangeTimeouts() {
        var request = makeRequest()
        request.reconnectTimeout = -1
        XCTAssertThrowsError(try request.validate())
    }

    func testExcludedRoutesRules() {
        var request = makeRequest()
        request.excludedRoutes = ["104.16.0.0/13", "1.2.3.4"]
        XCTAssertNoThrow(try request.validate())
        XCTAssertEqual(request.excludedNetworks.map(\.description), ["104.16.0.0/13", "1.2.3.4/32"])
        request.excludedRoutes = ["104.16.0.0/13; id"]
        XCTAssertThrowsError(try request.validate())
        request.excludedRoutes = Array(repeating: "10.0.0.0/8", count: SplitRouteFilter.excludedLimit + 1)
        XCTAssertThrowsError(try request.validate())
    }

    func testDecodesRequestWithoutExcludedRoutes() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(makeRequest())) as? [String: Any])
        object.removeValue(forKey: "excludedRoutes")
        let request = try JSONDecoder().decode(TunnelRequest.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(request.excludedRoutes)
        XCTAssertTrue(request.excludedNetworks.isEmpty)
    }
}

final class VPNProfileCodingTests: XCTestCase {
    func testDecodesProfileSavedBeforeExcludedRoutes() throws {
        let json = """
        [{"autoReconnect":true,"batchMode":true,"connectOnLaunch":false,"disableUDP":false,"dtlsAttemptPeriod":25,
          "gateway":"https://vpn.example.com/","groupName":"","id":"3CED9A43-4CC6-4D5B-8F7A-0E8364033073",
          "minimizeOnConnect":false,"name":"bb","protocolName":"anyconnect","reconnectTimeout":300,
          "reportedOS":"mac-intel","savePassword":true,"tokenMode":"none","useSystemProxy":false,"username":"user"}]
        """
        let profiles = try JSONDecoder().decode([VPNProfile].self, from: Data(json.utf8))
        XCTAssertEqual(profiles.first?.name, "bb")
        XCTAssertNil(profiles.first?.excludedRoutes)
        XCTAssertNil(profiles.first?.excludedRouteGroups)
    }
}

final class RouteGroupTests: XCTestCase {
    private let office = RouteGroup(id: "office", name: "Office", networks: ["10.0.0.0/8", "172.64.0.0/13"])

    func testParseSplitsNormalizesAndCollectsInvalid() {
        let parsed = ExcludedRoutes.parse("104.16.0.0/13, 1.2.3.4\n 10.1.2.3/8  bad\n104.16.0.0/13\n1.2.3.4/40")
        XCTAssertEqual(parsed.networks, ["104.16.0.0/13", "1.2.3.4/32", "10.0.0.0/8"])
        XCTAssertEqual(parsed.invalid, ["bad", "1.2.3.4/40"])
        XCTAssertEqual(ExcludedRoutes.parse("  \n ").networks, [])
    }

    func testResolveUsesSelectedGroupsAndExtraWithoutDuplicates() {
        let groups = RouteGroup.builtIn + [office]
        let resolved = ExcludedRoutes.resolve(groupIDs: ["office", "missing"], groups: groups, extra: ["10.0.0.0/8", "5.6.7.8"])
        XCTAssertEqual(resolved, ["10.0.0.0/8", "172.64.0.0/13", "5.6.7.8/32"])
        XCTAssertEqual(
            ExcludedRoutes.resolve(groupIDs: ["cloudflare"], groups: groups, extra: []).count,
            SplitRouteFilter.cloudflareNetworks.count
        )
        XCTAssertTrue(ExcludedRoutes.resolve(groupIDs: [], groups: groups, extra: []).isEmpty)
    }

    func testCountLabelPlurals() {
        let russian = [1: "1 сеть", 2: "2 сети", 4: "4 сети", 5: "5 сетей", 11: "11 сетей", 14: "14 сетей", 21: "21 сеть", 22: "22 сети", 112: "112 сетей"]
        for (count, label) in russian {
            XCTAssertEqual(ExcludedRoutes.countLabel(count, language: "ru"), label)
        }
        let english = [0: "0 networks", 1: "1 network", 2: "2 networks", 21: "21 networks"]
        for (count, label) in english {
            XCTAssertEqual(ExcludedRoutes.countLabel(count, language: "en"), label)
        }
    }

    func testBuiltInFlag() {
        XCTAssertTrue(RouteGroup.cloudflare.isBuiltIn)
        XCTAssertTrue(RouteGroup.hetzner.isBuiltIn)
        XCTAssertFalse(office.isBuiltIn)
    }

    func testBuiltInGroupsAreValidAndFitTogether() {
        let ids = RouteGroup.builtIn.map(\.id)
        XCTAssertEqual(ids, ["cloudflare", "google-cloud", "hetzner", "selectel", "yandex-cloud"])
        XCTAssertEqual(Set(ids).count, ids.count)
        for group in RouteGroup.builtIn {
            XCTAssertFalse(group.networks.isEmpty, group.name)
            for network in group.networks {
                XCTAssertEqual(IPv4Network.parseRoute(network)?.description, network, "\(group.name): \(network)")
            }
        }
        let all = ExcludedRoutes.resolve(groupIDs: ids, groups: RouteGroup.builtIn, extra: [])
        XCTAssertLessThanOrEqual(all.count, SplitRouteFilter.excludedLimit)
    }

    func testNewProfileExcludesNothing() {
        let profile = VPNProfile(name: "new", gateway: "https://vpn.example.com/")
        XCTAssertNil(profile.excludedRouteGroups)
        XCTAssertNil(profile.excludedRoutes)
        XCTAssertTrue(ExcludedRoutes.resolve(
            groupIDs: profile.excludedRouteGroups ?? [],
            groups: RouteGroup.builtIn,
            extra: profile.excludedRoutes ?? []
        ).isEmpty)
    }

    func testGoogleCloudPresetCoversEuropeWest4() {
        let networks = RouteGroup.googleCloud.networks.compactMap(IPv4Network.parseRoute)
        let host = IPv4Network.parseNetwork("34.12.0.1")!
        XCTAssertTrue(networks.contains { $0.contains(host) })
    }

    func testAdoptsCloudflareFromExtraRoutes() {
        var profile = VPNProfile(name: "bb", gateway: "https://vpn.example.com/")
        profile.excludedRoutes = SplitRouteFilter.cloudflareNetworks + ["10.0.0.0/8"]
        profile.adoptBuiltInRouteGroups()
        XCTAssertEqual(profile.excludedRouteGroups, ["cloudflare"])
        XCTAssertEqual(profile.excludedRoutes, ["10.0.0.0/8"])
        profile.adoptBuiltInRouteGroups()
        XCTAssertEqual(profile.excludedRouteGroups, ["cloudflare"])

        var onlyCloudflare = VPNProfile(name: "x", gateway: "y")
        onlyCloudflare.excludedRoutes = SplitRouteFilter.cloudflareNetworks
        onlyCloudflare.adoptBuiltInRouteGroups()
        XCTAssertNil(onlyCloudflare.excludedRoutes)
        XCTAssertEqual(onlyCloudflare.excludedRouteGroups, ["cloudflare"])
    }

    func testKeepsPartialCloudflareAsExtraRoutes() {
        var profile = VPNProfile(name: "bb", gateway: "y")
        profile.excludedRoutes = ["104.16.0.0/13"]
        profile.adoptBuiltInRouteGroups()
        XCTAssertNil(profile.excludedRouteGroups)
        XCTAssertEqual(profile.excludedRoutes, ["104.16.0.0/13"])
    }
}

final class HelperEventCodingTests: XCTestCase {
    func testRoundTrip() throws {
        let status = TunnelStatus(phase: .connected, profileName: "bb", info: TunnelInfo(interfaceName: "utun9", ipv4Address: "10.0.0.2"))
        let data = try XCTUnwrap(HelperEvent.status(status).encoded())
        guard case .status(let decoded) = HelperEvent.decode(data) else {
            return XCTFail("decoded wrong case")
        }
        XCTAssertEqual(decoded, status)
    }
}

final class SplitRouteFilterTests: XCTestCase {
    private let homeLAN = IPv4Network(address: IPv4Network.parseAddress("192.168.1.31")!, prefixLength: 24)!

    private func environment(_ routes: [(String, String)]) -> [String: String] {
        var result = ["reason": "connect", "TUNDEV": "utun9", "CISCO_SPLIT_INC": String(routes.count)]
        for (index, route) in routes.enumerated() {
            result["CISCO_SPLIT_INC_\(index)_ADDR"] = route.0
            result["CISCO_SPLIT_INC_\(index)_MASKLEN"] = route.1
            result["CISCO_SPLIT_INC_\(index)_PROTOCOL"] = "0"
        }
        return result
    }

    func testParseAddressIsStrict() {
        XCTAssertEqual(IPv4Network.parseAddress("10.20.30.40"), 0x0A14_1E28)
        for bad in ["1.2.3", "256.1.1.1", "1.2.3.4.5", " 1.2.3.4", "1.2.3.a", "1..3.4", "1.2.3.4/24", "1.2.3.$(id)"] {
            XCTAssertNil(IPv4Network.parseAddress(bad), bad)
        }
    }

    func testParseRouteAcceptsDottedMaskAndLength() {
        XCTAssertEqual(IPv4Network.parseRoute("192.168.1.0/255.255.255.0")?.description, "192.168.1.0/24")
        XCTAssertEqual(IPv4Network.parseRoute("10.20.0.0/19")?.description, "10.20.0.0/19")
        XCTAssertNil(IPv4Network.parseRoute("10.0.0.0/255.0.255.0"))
    }

    func testDropsOnlyRoutesInsideLocalNetwork() {
        let input = environment([("10.20.30.40", "32"), ("192.168.1.0", "24"), ("192.168.0.0", "16"), ("192.168.1.128", "25")])
        let result = SplitRouteFilter.filter(environment: input, localNetworks: [homeLAN])
        XCTAssertEqual(result.dropped.map(\.description), ["192.168.1.0/24", "192.168.1.128/25"])
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC"], "2")
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC_0_ADDR"], "10.20.30.40")
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC_1_ADDR"], "192.168.0.0")
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC_1_MASKLEN"], "16")
        XCTAssertNil(result.environment["CISCO_SPLIT_INC_2_ADDR"])
        XCTAssertEqual(result.environment["reason"], "connect")
    }

    func testKeepsEnvironmentWhenEverythingWouldBeDropped() {
        let input = environment([("192.168.1.0", "24")])
        let result = SplitRouteFilter.filter(environment: input, localNetworks: [homeLAN])
        XCTAssertTrue(result.dropped.isEmpty)
        XCTAssertEqual(result.environment, input)
    }

    func testKeepsUnparsableEntries() {
        let input = environment([("not-an-ip", "24"), ("192.168.1.0", "24")])
        let result = SplitRouteFilter.filter(environment: input, localNetworks: [homeLAN])
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC"], "1")
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC_0_ADDR"], "not-an-ip")
    }

    func testFullTunnelUntouched() {
        let input = ["reason": "connect", "TUNDEV": "utun9"]
        XCTAssertEqual(SplitRouteFilter.filter(environment: input, localNetworks: [homeLAN]).environment, input)
    }

    func testParseNetworkAcceptsBareAddressAndTrims() {
        XCTAssertEqual(IPv4Network.parseNetwork(" 1.2.3.4 ")?.description, "1.2.3.4/32")
        XCTAssertEqual(IPv4Network.parseNetwork("104.16.0.0/13")?.description, "104.16.0.0/13")
        for bad in ["", "abc", "1.2.3.4/33", "1.2.3.4/24;id", "$(id)/8"] {
            XCTAssertNil(IPv4Network.parseNetwork(bad), bad)
        }
    }

    func testCloudflarePresetIsCanonical() {
        for route in SplitRouteFilter.cloudflareNetworks {
            XCTAssertEqual(IPv4Network.parseRoute(route)?.description, route)
        }
    }

    func testDropsRoutesInsideExcludedNetworks() {
        let excluded = SplitRouteFilter.cloudflareNetworks.compactMap(IPv4Network.parseRoute)
        let input = environment([("104.16.0.0", "13"), ("10.20.0.0", "19"), ("104.21.83.207", "32"), ("104.0.0.0", "8")])
        let result = SplitRouteFilter.filter(environment: input, localNetworks: [], excludedNetworks: excluded)
        XCTAssertEqual(result.dropped.map(\.description), ["104.16.0.0/13", "104.21.83.207/32"])
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC"], "2")
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC_0_ADDR"], "10.20.0.0")
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC_1_ADDR"], "104.0.0.0")
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC_1_MASKLEN"], "8")
    }

    func testCombinesLocalAndExcludedNetworks() {
        let excluded = [IPv4Network.parseRoute("172.64.0.0/13")!]
        let input = environment([("192.168.1.0", "24"), ("172.64.0.0", "13"), ("10.20.0.0", "19")])
        let result = SplitRouteFilter.filter(environment: input, localNetworks: [homeLAN], excludedNetworks: excluded)
        XCTAssertEqual(result.dropped.map(\.description), ["192.168.1.0/24", "172.64.0.0/13"])
        XCTAssertEqual(result.environment["CISCO_SPLIT_INC"], "1")
    }

    func testKeepsEnvironmentWhenExclusionsCoverEverything() {
        let input = environment([("104.16.0.0", "13")])
        let result = SplitRouteFilter.filter(environment: input, localNetworks: [], excludedNetworks: [IPv4Network.parseRoute("104.0.0.0/8")!])
        XCTAssertTrue(result.dropped.isEmpty)
        XCTAssertEqual(result.environment, input)
    }

    func testScriptCommandRoundTrip() {
        XCTAssertEqual(SplitRouteFilter.scriptCommand(excluding: []), HelperConstants.vpncScriptCommand)
        let networks = SplitRouteFilter.cloudflareNetworks.compactMap(IPv4Network.parseRoute)
        let command = SplitRouteFilter.scriptCommand(excluding: networks)
        XCTAssertTrue(command.hasPrefix(HelperConstants.vpncScriptCommand + " "))
        let arguments = command.split(separator: " ").map(String.init)
        XCTAssertEqual(arguments.dropLast().last, SplitRouteFilter.excludeArgument)
        XCTAssertTrue(arguments.last!.allSatisfy { "0123456789./,".contains($0) })
        XCTAssertEqual(SplitRouteFilter.excludedNetworks(arguments: arguments), networks)
        XCTAssertTrue(SplitRouteFilter.excludedNetworks(arguments: ["SplitConnectHelper", "--vpnc-script"]).isEmpty)
    }

    func testLocalNetworksSkipsTunnels() {
        let networks = SplitRouteFilter.localNetworks(excluding: "utun9")
        XCTAssertFalse(networks.contains { $0.address >> 24 == 127 })
    }
}

final class DomainBypassTests: XCTestCase {
    func testParseSeparatesNetworksDomainsAndInvalid() {
        let parsed = ExcludedRoutes.parse("104.16.0.0/13 ChatGPT.com. api.openai.com\nchatgpt.com bad_name -x.com 1.2.3.4 localhost")
        XCTAssertEqual(parsed.networks, ["104.16.0.0/13", "1.2.3.4/32"])
        XCTAssertEqual(parsed.domains, ["chatgpt.com", "api.openai.com"])
        XCTAssertEqual(parsed.invalid, ["bad_name", "-x.com", "localhost"])
    }

    func testNormalizedDomainRules() {
        XCTAssertEqual(ExcludedRoutes.normalizedDomain("xn--80ak6aa92e.com"), "xn--80ak6aa92e.com")
        XCTAssertNil(ExcludedRoutes.normalizedDomain("example.123"))
        XCTAssertNil(ExcludedRoutes.normalizedDomain("пример.рф"))
        XCTAssertNil(ExcludedRoutes.normalizedDomain(String(repeating: "a", count: 64) + ".com"))
        XCTAssertNil(ExcludedRoutes.normalizedDomain("a..com"))
    }

    func testResolveDomainsFromGroupsAndExtra() {
        let groups = [RouteGroup(id: "ai", name: "AI", networks: [], domains: ["chatgpt.com", "claude.ai"])]
        XCTAssertEqual(
            ExcludedRoutes.resolveDomains(groupIDs: ["ai", "missing"], groups: groups, extra: ["CLAUDE.ai", "example.org"]),
            ["chatgpt.com", "claude.ai", "example.org"]
        )
        XCTAssertTrue(ExcludedRoutes.resolveDomains(groupIDs: [], groups: groups, extra: []).isEmpty)
    }

    func testDomainCountLabels() {
        XCTAssertEqual(ExcludedRoutes.domainCountLabel(1, language: "en"), "1 domain")
        XCTAssertEqual(ExcludedRoutes.domainCountLabel(3, language: "en"), "3 domains")
        let russian = [1: "1 домен", 3: "3 домена", 5: "5 доменов", 12: "12 доменов", 21: "21 домен"]
        for (count, label) in russian {
            XCTAssertEqual(ExcludedRoutes.domainCountLabel(count, language: "ru"), label)
        }
    }

    func testGroupDecodesWithoutDomainsAndKeepsThem() throws {
        let old = try JSONDecoder().decode(RouteGroup.self, from: Data(#"{"id":"x","name":"X","networks":["10.0.0.0/8"]}"#.utf8))
        XCTAssertNil(old.domains)
        let group = RouteGroup(id: "y", name: "Y", networks: [], domains: ["chatgpt.com"])
        let decoded = try JSONDecoder().decode(RouteGroup.self, from: JSONEncoder().encode(group))
        XCTAssertEqual(decoded.domains, ["chatgpt.com"])
        XCTAssertEqual(decoded.entries, ["chatgpt.com"])
    }

    func testBypassHostsRequestValidation() {
        let session = UUID()
        XCTAssertNoThrow(try BypassHostsRequest(sessionID: session, addresses: ["104.18.35.156", "10.1.2.3"]).validate())
        for bad in ["127.0.0.1", "0.1.2.3", "224.0.0.1", "1.2.3", "1.2.3.4/32"] {
            XCTAssertThrowsError(try BypassHostsRequest(sessionID: session, addresses: [bad]).validate(), bad)
        }
        let tooMany = (0..<(BypassHostsRequest.limit + 1)).map { "10.0.\($0 / 250).\($0 % 250 + 1)" }
        XCTAssertThrowsError(try BypassHostsRequest(sessionID: session, addresses: tooMany).validate())
    }
}

final class RoutesLogicTests: XCTestCase {
    private func info() -> TunnelInfo {
        var info = TunnelInfo(interfaceName: "utun9")
        info.routes = [
            TunnelRoute(network: "10.20.0.0/19", kind: .tunnel),
            TunnelRoute(network: "104.16.0.0/13", kind: .bypassExcluded),
            TunnelRoute(network: "203.0.113.0/24", kind: .bypassExcluded),
            TunnelRoute(network: "192.168.1.0/24", kind: .bypassLocal),
        ]
        info.bypassHosts = [
            BypassHostRoute(address: "104.18.32.47", active: true, error: nil),
            BypassHostRoute(address: "10.20.1.5", active: false, error: "conflicting route exists"),
        ]
        return info
    }

    func testRowsKindsAndReasons() {
        let rows = RoutesLogic.rows(
            info: info(),
            domainsByAddress: ["104.18.32.47": ["chatgpt.com"]],
            groups: [RouteGroup.cloudflare],
            extraNetworks: ["203.0.113.0/24"]
        )
        XCTAssertEqual(rows.map(\.network), ["10.20.0.0/19", "104.16.0.0/13", "203.0.113.0/24", "192.168.1.0/24", "104.18.32.47/32", "10.20.1.5/32"])
        XCTAssertEqual(rows.map(\.isBypass), [false, true, true, true, true, false])
        XCTAssertEqual(rows[1].reason, "Cloudflare")
        XCTAssertTrue(rows[4].reason.contains("chatgpt.com"))
        XCTAssertTrue(rows[5].reason.contains("conflicting route exists"))
    }

    func testLongestMatchPrefersHostRoute() {
        let rows = RoutesLogic.rows(info: info(), domainsByAddress: [:], groups: [], extraNetworks: [])
        let address = IPv4Network.parseAddress("104.18.32.47")!
        XCTAssertEqual(RoutesLogic.longestMatch(address: address, in: rows)?.network, "104.18.32.47/32")
        XCTAssertEqual(RoutesLogic.longestMatch(address: IPv4Network.parseAddress("10.20.3.3")!, in: rows)?.network, "10.20.0.0/19")
        XCTAssertNil(RoutesLogic.longestMatch(address: IPv4Network.parseAddress("8.8.8.8")!, in: rows))
    }

    func testParseRouteGetOutput() {
        let output = """
           route to: 104.18.35.156
        destination: 104.16.0.0
               mask: 255.248.0.0
          interface: utun8
              flags: <UP,DONE,STATIC>
        """
        XCTAssertEqual(RoutesLogic.parseRouteGet(output), RouteGetResult(interface: "utun8", gateway: nil))
        let viaGateway = "    gateway: 192.168.1.1\n  interface: en0\n"
        XCTAssertEqual(RoutesLogic.parseRouteGet(viaGateway), RouteGetResult(interface: "en0", gateway: "192.168.1.1"))
    }
}


final class SystemRouteTableTests: XCTestCase {
    private let sample = """
    Routing tables

    Internet:
    Destination        Gateway            Flags               Netif Expire
    default            192.168.1.1        UGScg                 en0
    0/1                10.33.0.2          UGSc               utun22
    0/1                192.168.1.1        UGScIg                en0
    104.16/13          10.99.0.5          UGSc                utun9
    128.0/1            10.33.0.2          UGSc               utun22
    128.0/1            192.168.1.1        UGScI                 en0
    10.99.0.5          10.99.0.5          UH                  utun9
    172.64.155.209     192.168.1.1        UGHS                  en0
    192.168.1          link#14            UCS                   en0      !
    198.51.100.7/32    10.99.0.5          UGSc                utun9
    """

    private func address(_ text: String) -> UInt32 { IPv4Network.parseAddress(text)! }

    func testParseDestinationForms() {
        XCTAssertEqual(SystemRouteTable.parseDestination("default")?.description, "0.0.0.0/0")
        XCTAssertEqual(SystemRouteTable.parseDestination("0/1")?.description, "0.0.0.0/1")
        XCTAssertEqual(SystemRouteTable.parseDestination("128.0/1")?.description, "128.0.0.0/1")
        XCTAssertEqual(SystemRouteTable.parseDestination("10.197/19")?.description, "10.197.0.0/19")
        XCTAssertEqual(SystemRouteTable.parseDestination("192.168.1")?.description, "192.168.1.0/24")
        XCTAssertEqual(SystemRouteTable.parseDestination("169.254")?.description, "169.254.0.0/16")
        XCTAssertEqual(SystemRouteTable.parseDestination("198.51.100.7/32")?.description, "198.51.100.7/32")
        XCTAssertNil(SystemRouteTable.parseDestination("fe80::/64"))
        XCTAssertNil(SystemRouteTable.parseDestination("Destination"))
    }

    func testParseSkipsHostAndScopedRoutes() {
        let routes = SystemRouteTable.parse(sample)
        XCTAssertEqual(routes.count, 6)
        XCTAssertFalse(routes.contains { $0.network.prefixLength == 32 && $0.interface == "en0" })
        XCTAssertEqual(routes.filter { $0.network.description == "0.0.0.0/1" }.map(\.interface), ["utun22"])
    }

    func testAddressCoveredByTunnelGoesThroughOtherVPN() {
        let routes = SystemRouteTable.parse(sample)
        let decision = SystemRouteTable.decide(address: address("104.18.32.47"), routes: routes, tunnelInterface: "utun9")
        XCTAssertEqual(decision, .via(SystemRoute(network: IPv4Network(address: 0, prefixLength: 1)!, gateway: "10.33.0.2", interface: "utun22")))
    }

    func testAddressOutsideTunnelNeedsNoRoute() {
        let routes = SystemRouteTable.parse(sample)
        XCTAssertEqual(SystemRouteTable.decide(address: address("172.64.155.209"), routes: routes, tunnelInterface: "utun9"), .notNeeded)
    }

    func testWithoutOtherVPNFallsBackToDefault() {
        let routes = SystemRouteTable.parse(sample).filter { $0.interface != "utun22" }
        guard case .via(let route) = SystemRouteTable.decide(address: address("198.51.100.7"), routes: routes, tunnelInterface: "utun9") else {
            return XCTFail("expected a path")
        }
        XCTAssertEqual(route.interface, "en0")
        XCTAssertEqual(route.gatewayAddress, "192.168.1.1")
    }

    func testNoPathWhenOnlyTunnelCoversAddress() {
        let routes = SystemRouteTable.parse(sample).filter { $0.interface == "utun9" }
        XCTAssertEqual(SystemRouteTable.decide(address: address("198.51.100.7"), routes: routes, tunnelInterface: "utun9"), .noPath)
    }
}
