import Foundation

final class TunnelSession: OpenConnectLogTarget, @unchecked Sendable {
    let request: TunnelRequest
    private weak var controller: TunnelController?

    private let lock = NSLock()
    private var vpninfo: OpaquePointer?
    private var commandFD: Int32 = -1
    private var cancelled = false
    private var connected = false
    private var lastError: String?

    init(request: TunnelRequest, controller: TunnelController) {
        self.request = request
        self.controller = controller
    }

    func start() {
        let thread = Thread { [self] in
            let error = execute()
            controller?.sessionEnded(self, error: error, byUser: isCancelled)
        }
        thread.name = "SplitConnect tunnel"
        thread.stackSize = 4 << 20
        thread.start()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let fd = commandFD
        lock.unlock()
        if fd >= 0 {
            _ = sc_send_command(fd, OpenConnect.commandCancel)
        }
    }

    func requestStats() {
        lock.lock()
        let fd = connected ? commandFD : -1
        lock.unlock()
        if fd >= 0 {
            _ = sc_send_command(fd, OpenConnect.commandStats)
        }
    }

    func reconnect() {
        lock.lock()
        let fd = connected ? commandFD : -1
        lock.unlock()
        if fd >= 0 {
            _ = sc_send_command(fd, OpenConnect.commandPause)
        }
    }

    var currentVPN: OpaquePointer? {
        lock.lock()
        defer { lock.unlock() }
        return vpninfo
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func openConnectLog(level: Int32, message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if level == PRG_ERR {
            lastError = trimmed
        }
        controller?.sessionLog(level: Int(level), message: trimmed)
    }

    fileprivate func handleStats(_ stats: oc_stats) {
        controller?.sessionStats(TunnelStats(
            rxBytes: stats.rx_bytes,
            txBytes: stats.tx_bytes,
            rxPackets: stats.rx_pkts,
            txPackets: stats.tx_pkts
        ))
    }

    fileprivate func handleReconnected() {
        guard let vpn = currentVPN else { return }
        controller?.sessionReconnected(self, info: collectInfo(vpn))
    }

    private func execute() -> String? {
        let privdata = Unmanaged.passUnretained(self).toOpaque()
        guard let vpn = sc_vpninfo_new(OpenConnect.userAgent, tunnelValidatePeerCert, tunnelProcessForm, privdata) else {
            return "Could not initialize libopenconnect"
        }
        var temporaryDirectory: URL?
        lock.lock()
        vpninfo = vpn
        lock.unlock()
        defer {
            lock.lock()
            commandFD = -1
            vpninfo = nil
            connected = false
            lock.unlock()
            openconnect_vpninfo_free(vpn)
            if let temporaryDirectory {
                try? FileManager.default.removeItem(at: temporaryDirectory)
            }
        }

        openconnect_set_loglevel(vpn, request.verboseLogging ? Int32(PRG_DEBUG) : Int32(PRG_INFO))
        let fd = openconnect_setup_cmd_pipe(vpn)
        lock.lock()
        commandFD = fd
        lock.unlock()
        if isCancelled { return nil }

        guard openconnect_set_protocol(vpn, request.protocolName) == 0 else {
            return "Protocol “\(request.protocolName)” is not supported"
        }
        _ = openconnect_set_reported_os(vpn, request.reportedOS)
        guard openconnect_parse_url(vpn, request.connectURL) == 0 else {
            return "Invalid connection address"
        }
        if let pem = request.caCertPEM {
            do {
                let directory = try Self.makePrivateDirectory()
                temporaryDirectory = directory
                let file = directory.appendingPathComponent("ca.pem")
                FileManager.default.createFile(atPath: file.path, contents: Data(pem.utf8), attributes: [.posixPermissions: 0o600])
                _ = openconnect_set_cafile(vpn, file.path)
                openconnect_set_system_trust(vpn, 0)
            } catch {
                return "Could not prepare the CA certificate: \(error.localizedDescription)"
            }
        }
        if let certificate = request.clientCertPath {
            let status = withOptionalCString(request.clientKeyPath) { openconnect_set_client_cert(vpn, certificate, $0) }
            guard status == 0 else { return "Could not load the client certificate" }
        }
        if let proxy = request.proxy, openconnect_set_http_proxy(vpn, proxy) != 0 {
            return "Invalid proxy"
        }
        openconnect_set_stats_handler(vpn, tunnelStatsHandler)
        openconnect_set_reconnected_handler(vpn, tunnelReconnected)
        guard openconnect_set_cookie(vpn, request.cookie) == 0 else {
            return "Invalid session cookie"
        }

        var status = openconnect_make_cstp_connection(vpn)
        if isCancelled { return nil }
        guard status == 0 else {
            return lastError ?? "The server did not accept the connection (code \(status))"
        }
        guard openconnect_check_peer_cert_hash(vpn, request.serverCertHash) == 0 else {
            return "Server certificate differs from the one at sign-in; connection aborted"
        }
        if !request.disableDTLS, openconnect_setup_dtls(vpn, Int32(request.dtlsAttemptPeriod)) != 0 {
            controller?.sessionLog(level: Int(PRG_INFO), message: "DTLS unavailable, traffic will go over TLS")
        }
        status = openconnect_setup_tun_device(vpn, SplitRouteFilter.scriptCommand(excluding: request.excludedNetworks), nil)
        if isCancelled { return nil }
        guard status == 0 else {
            return lastError ?? "Could not configure the network interface (code \(status))"
        }

        lock.lock()
        connected = true
        lock.unlock()
        let info = collectInfo(vpn)
        reportLocalRouteConflicts(vpn, info: info)
        controller?.sessionConnected(self, info: info)

        repeat {
            status = openconnect_mainloop(vpn, Int32(request.reconnectTimeout), Int32(RECONNECT_INTERVAL_MIN))
            if status == 0, !isCancelled {
                controller?.sessionLog(level: Int(PRG_INFO), message: "Reconnecting on request")
            }
        } while status == 0 && !isCancelled
        if isCancelled { return nil }
        return lastError ?? "Connection ended (code \(status))"
    }

    private func collectInfo(_ vpn: OpaquePointer) -> TunnelInfo {
        var info = TunnelInfo()
        info.interfaceName = OpenConnect.string(openconnect_get_ifname(vpn))
        info.cstpCipher = OpenConnect.string(openconnect_get_cstp_cipher(vpn))
        info.dtlsCipher = OpenConnect.string(openconnect_get_dtls_cipher(vpn))

        var ipInfo: UnsafePointer<oc_ip_info>?
        var cstpOptions: UnsafePointer<oc_vpn_option>?
        var dtlsOptions: UnsafePointer<oc_vpn_option>?
        guard openconnect_get_ip_info(vpn, &ipInfo, &cstpOptions, &dtlsOptions) == 0 else { return info }
        var rawRoutes: [String] = []

        if let ip = ipInfo?.pointee {
            info.ipv4Address = OpenConnect.string(ip.addr)
            info.ipv4Netmask = OpenConnect.string(ip.netmask)
            info.ipv6Address = OpenConnect.string(ip.addr6)
            info.dnsServers = [ip.dns.0, ip.dns.1, ip.dns.2].compactMap { OpenConnect.string($0) }
            info.domain = OpenConnect.string(ip.domain)
            info.gateway = OpenConnect.string(ip.gateway_addr)
            var include = ip.split_includes
            while let current = include {
                info.splitIncludeCount += 1
                if let route = OpenConnect.string(current.pointee.route) {
                    rawRoutes.append(route)
                }
                include = current.pointee.next
            }
            var dns = ip.split_dns
            while let current = dns {
                if let route = OpenConnect.string(current.pointee.route) {
                    info.splitDNSDomains.append(route)
                }
                dns = current.pointee.next
            }
        }
        info.routes = classifyRoutes(rawRoutes, interface: info.interfaceName).routes

        var option = cstpOptions
        while let current = option {
            if let name = OpenConnect.string(current.pointee.option), name.caseInsensitiveCompare("X-CSTP-Banner") == .orderedSame,
               let value = OpenConnect.string(current.pointee.value) {
                info.banner = value.removingPercentEncoding ?? value
            }
            option = UnsafePointer(current.pointee.next)
        }
        return info
    }

    private func classifyRoutes(_ rawRoutes: [String], interface: String?) -> (routes: [TunnelRoute], allDropped: Bool) {
        let localNetworks = SplitRouteFilter.localNetworks(excluding: interface)
        let excludedNetworks = request.excludedNetworks
        let routes = rawRoutes.map { raw -> TunnelRoute in
            guard let network = IPv4Network.parseRoute(raw) else { return TunnelRoute(network: raw, kind: .tunnel) }
            let kind: TunnelRouteKind
            if localNetworks.contains(where: { $0.contains(network) }) {
                kind = .bypassLocal
            } else if excludedNetworks.contains(where: { $0.contains(network) }) {
                kind = .bypassExcluded
            } else {
                kind = .tunnel
            }
            return TunnelRoute(network: network.description, kind: kind)
        }
        let allDropped = !routes.isEmpty && routes.allSatisfy { $0.kind != .tunnel }
        if allDropped {
            return (routes.map { TunnelRoute(network: $0.network, kind: .tunnel) }, true)
        }
        return (routes, false)
    }

    private func reportLocalRouteConflicts(_ vpn: OpaquePointer, info: TunnelInfo) {
        var ipInfo: UnsafePointer<oc_ip_info>?
        var cstpOptions: UnsafePointer<oc_vpn_option>?
        var dtlsOptions: UnsafePointer<oc_vpn_option>?
        guard openconnect_get_ip_info(vpn, &ipInfo, &cstpOptions, &dtlsOptions) == 0, let ip = ipInfo?.pointee else { return }
        var rawRoutes: [String] = []
        var include = ip.split_includes
        while let current = include {
            if let route = OpenConnect.string(current.pointee.route) {
                rawRoutes.append(route)
            }
            include = current.pointee.next
        }
        let classified = classifyRoutes(rawRoutes, interface: info.interfaceName)
        if classified.allDropped {
            controller?.sessionLog(
                level: Int(PRG_INFO),
                message: "All server routes fall into the local network or profile exclusions; keeping them in the tunnel"
            )
            return
        }
        for route in classified.routes {
            switch route.kind {
            case .tunnel:
                continue
            case .bypassExcluded:
                controller?.sessionLog(level: Int(PRG_INFO), message: "Route \(route.network) is excluded in the profile and bypasses the tunnel")
            case .bypassLocal:
                controller?.sessionLog(level: Int(PRG_INFO), message: "Route \(route.network) matches the Mac's local network and stays there instead of the tunnel")
            }
        }
    }

    private static func makePrivateDirectory() throws -> URL {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("splitconnect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return directory
    }
}

private func tunnelSession(_ privdata: UnsafeMutableRawPointer?) -> TunnelSession? {
    guard let privdata else { return nil }
    return Unmanaged<TunnelSession>.fromOpaque(privdata).takeUnretainedValue()
}

private let tunnelValidatePeerCert: openconnect_validate_peer_cert_vfn = { privdata, _ in
    guard let session = tunnelSession(privdata), let vpn = session.currentVPN else { return 1 }
    return openconnect_check_peer_cert_hash(vpn, session.request.serverCertHash) == 0 ? 0 : 1
}

private let tunnelProcessForm: openconnect_process_auth_form_vfn = { _, _ in
    OC_FORM_RESULT_CANCELLED
}

private let tunnelStatsHandler: openconnect_stats_vfn = { privdata, stats in
    guard let stats else { return }
    tunnelSession(privdata)?.handleStats(stats.pointee)
}

private let tunnelReconnected: openconnect_reconnected_vfn = { privdata in
    tunnelSession(privdata)?.handleReconnected()
}
