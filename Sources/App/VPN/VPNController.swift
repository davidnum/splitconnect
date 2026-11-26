import AppKit
import Foundation
import Observation

enum ConnectionPhase: Equatable {
    case idle
    case authenticating
    case connecting
    case connected
    case disconnecting

    var title: String {
        switch self {
        case .idle: String(localized: "Disconnected")
        case .authenticating: String(localized: "Signing in…")
        case .connecting: String(localized: "Connecting…")
        case .connected: String(localized: "Connected")
        case .disconnecting: String(localized: "Disconnecting…")
        }
    }

    var isTransitioning: Bool {
        self == .authenticating || self == .connecting || self == .disconnecting
    }
}

@MainActor
@Observable
final class VPNController: AuthSessionDelegate {
    let profiles: ProfileStore
    let routeGroups: RouteGroupStore
    let log: LogStore

    private(set) var phase: ConnectionPhase = .idle
    private(set) var activeProfileID: UUID?
    private(set) var tunnelStatus = TunnelStatus()
    private(set) var stats: TunnelStats?
    private(set) var helperState: HelperInstallState = .notInstalled
    private(set) var isInstallingHelper = false

    var lastError: String?
    var formPrompt: AuthFormPrompt?
    var certPrompt: CertTrustPrompt?
    var bannerText: String?
    var helperPromptVisible = false
    private(set) var mainWindowRequest = 0
    private(set) var hideWindowRequest = 0

    @ObservationIgnored private let helper = HelperClient()
    @ObservationIgnored private var authSession: AuthSession?
    @ObservationIgnored private var formContinuation: CheckedContinuation<AuthFormResponse?, Never>?
    @ObservationIgnored private var certContinuation: CheckedContinuation<CertTrustDecision, Never>?
    @ObservationIgnored private var pendingProfileAfterInstall: UUID?
    @ObservationIgnored private var userRequestedDisconnect = false
    @ObservationIgnored private var statsTimer: Timer?
    @ObservationIgnored private var reconnectAttempts = 0
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var authCancelledByUser = false
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var bypassTimer: Timer?
    @ObservationIgnored private var bypassTask: Task<Void, Never>?
    @ObservationIgnored private var sentBypassAddresses: [String]?

    private(set) var bypassDomainsByAddress: [String: [String]] = [:]
    private(set) var unresolvedBypassDomains: [String] = []
    private(set) var bypassRefreshedAt: Date?

    init(profiles: ProfileStore, routeGroups: RouteGroupStore, log: LogStore) {
        self.profiles = profiles
        self.routeGroups = routeGroups
        self.log = log
        helper.onEvent = { [weak self] event in self?.handle(event) }
        helper.onConnectionLost = { [weak self] in self?.helperConnectionLost() }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.systemDidWake() }
        }
    }

    private func systemDidWake() {
        guard phase == .connected else { return }
        log.append("Mac woke up, reconnecting the tunnel")
        helper.reconnect()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            self?.refreshBypassHosts(force: true)
        }
    }

    func refreshBypassHosts() {
        refreshBypassHosts(force: true)
    }

    private func refreshBypassHosts(force: Bool) {
        guard phase == .connected, let profile = activeProfile, let sessionID = tunnelStatus.sessionID else { return }
        let domains = ExcludedRoutes.resolveDomains(
            groupIDs: profile.excludedRouteGroups ?? [],
            groups: routeGroups.allGroups,
            extra: profile.excludedDomains ?? []
        )
        if domains.isEmpty && (sentBypassAddresses ?? []).isEmpty {
            bypassDomainsByAddress = [:]
            unresolvedBypassDomains = []
            return
        }
        bypassTask?.cancel()
        bypassTask = Task { [weak self] in
            let resolved = await Task.detached(priority: .utility) {
                domains.map { (domain: $0, addresses: HostResolver.ipv4Addresses(for: $0)) }
            }.value
            guard let self, !Task.isCancelled, self.phase == .connected, self.tunnelStatus.sessionID == sessionID else { return }
            var byAddress: [String: [String]] = [:]
            var unresolved: [String] = []
            for entry in resolved {
                let usable = entry.addresses.filter(Self.isBypassableAddress)
                if usable.isEmpty { unresolved.append(entry.domain) }
                for address in usable { byAddress[address, default: []].append(entry.domain) }
            }
            let addresses = Array(byAddress.keys.sorted { (IPv4Network.parseAddress($0) ?? 0) < (IPv4Network.parseAddress($1) ?? 0) }
                .prefix(BypassHostsRequest.limit))
            self.bypassDomainsByAddress = byAddress
            self.unresolvedBypassDomains = unresolved
            self.bypassRefreshedAt = Date()
            if !unresolved.isEmpty {
                self.log.append("Could not resolve bypass domains: \(unresolved.joined(separator: ", "))", level: .error)
            }
            guard force || addresses != self.sentBypassAddresses else { return }
            do {
                if let error = try await self.helper.updateBypassHosts(BypassHostsRequest(sessionID: sessionID, addresses: addresses)) {
                    self.log.append("Bypass routes for domains were not applied: \(error)", level: .error)
                } else {
                    self.sentBypassAddresses = addresses
                    self.log.append("Bypass routes for domains: \(addresses.count) addresses from \(domains.count) domains")
                }
            } catch {
                self.log.append("Bypass routes for domains were not applied: \(error.localizedDescription)", level: .error)
            }
        }
    }

    private func startBypassRefresh() {
        stopBypassRefresh()
        refreshBypassHosts(force: true)
        bypassTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshBypassHosts(force: true) }
        }
    }

    private func stopBypassRefresh() {
        bypassTimer?.invalidate()
        bypassTimer = nil
        bypassTask?.cancel()
        bypassTask = nil
        sentBypassAddresses = nil
        bypassDomainsByAddress = [:]
        unresolvedBypassDomains = []
        bypassRefreshedAt = nil
    }

    nonisolated private static func isBypassableAddress(_ address: String) -> Bool {
        guard let value = IPv4Network.parseAddress(address) else { return false }
        let first = value >> 24
        return first != 0 && first != 127 && first < 224
    }

    var activeProfile: VPNProfile? { profiles.profile(id: activeProfileID) }

    var isBusy: Bool { phase != .idle }

    func phase(for profileID: UUID) -> ConnectionPhase {
        activeProfileID == profileID ? phase : .idle
    }

    func start(autoConnectProfileName: String? = nil) async {
        log.minimumLevel = AppSettings.verboseLogging ? .debug : .info
        log.append("SplitConnect \(Bundle.main.appVersion), libopenconnect \(OpenConnect.libraryVersion)")
        refreshHelperState()
        if helperState == .installed {
            await reattach()
        } else if helperState == .outdated {
            log.append("Helper is outdated or was installed by a different build; reinstall required", level: .info)
        }
        guard phase == .idle else { return }
        if let name = autoConnectProfileName {
            if let profile = profiles.profile(named: name) {
                connect(profile.id)
            } else {
                lastError = String(localized: "Profile “\(name)” not found")
            }
        } else if let profile = profiles.profiles.first(where: \.connectOnLaunch) {
            connect(profile.id)
        }
    }

    func refreshHelperState() {
        helperState = HelperInstaller.installState()
    }

    func connect(_ profileID: UUID) {
        guard phase == .idle, let profile = profiles.profile(id: profileID) else { return }
        reconnectTask?.cancel()
        refreshHelperState()
        guard helperState == .installed else {
            pendingProfileAfterInstall = profileID
            helperPromptVisible = true
            mainWindowRequest += 1
            return
        }
        lastError = nil
        bannerText = nil
        userRequestedDisconnect = false
        authCancelledByUser = false
        activeProfileID = profileID
        phase = .authenticating
        Task { await runConnect(profile) }
    }

    func disconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        switch phase {
        case .authenticating:
            cancelAuthentication()
        case .connecting, .connected:
            userRequestedDisconnect = true
            phase = .disconnecting
            Task {
                do {
                    try await helper.stop()
                } catch {
                    log.append(error.localizedDescription, level: .error)
                    finishIdle(error: error.localizedDescription)
                }
            }
        case .idle, .disconnecting:
            break
        }
    }

    func toggle(_ profileID: UUID) {
        if phase(for: profileID) == .idle && phase == .idle {
            connect(profileID)
        } else if activeProfileID == profileID {
            disconnect()
        }
    }

    func submitForm(_ response: AuthFormResponse?) {
        formPrompt = nil
        let continuation = formContinuation
        formContinuation = nil
        continuation?.resume(returning: response)
        if response == nil {
            cancelAuthentication()
        }
    }

    func resolveCertTrust(_ decision: CertTrustDecision) {
        certPrompt = nil
        let continuation = certContinuation
        certContinuation = nil
        continuation?.resume(returning: decision)
    }

    func installHelper() async {
        guard !isInstallingHelper else { return }
        guard phase == .idle else {
            lastError = String(localized: "Disconnect the VPN first")
            return
        }
        isInstallingHelper = true
        defer { isInstallingHelper = false }
        do {
            helper.reset()
            try await HelperInstaller.install()
            helper.reset()
            refreshHelperState()
            _ = try await helper.ping()
            log.append("Helper installed")
            helperPromptVisible = false
            if let profileID = pendingProfileAfterInstall {
                pendingProfileAfterInstall = nil
                connect(profileID)
            }
        } catch HelperInstallerError.cancelled {
            refreshHelperState()
        } catch {
            refreshHelperState()
            lastError = error.localizedDescription
            log.append(error.localizedDescription, level: .error)
        }
    }

    func uninstallHelper() async {
        guard !isInstallingHelper else { return }
        if phase != .idle {
            disconnect()
            try? await Task.sleep(for: .seconds(2))
        }
        isInstallingHelper = true
        defer { isInstallingHelper = false }
        do {
            helper.reset()
            try await HelperInstaller.uninstall()
            log.append("Helper removed")
        } catch HelperInstallerError.cancelled {
        } catch {
            lastError = error.localizedDescription
        }
        refreshHelperState()
    }

    func dismissHelperPrompt() {
        helperPromptVisible = false
        pendingProfileAfterInstall = nil
    }

    func setStatsPolling(_ active: Bool) {
        statsTimer?.invalidate()
        statsTimer = nil
        guard active, phase == .connected else { return }
        helper.requestStats()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.helper.requestStats() }
        }
    }

    func prepareForQuit() async {
        reconnectTask?.cancel()
        if phase == .authenticating {
            cancelAuthentication()
        }
        guard AppSettings.disconnectOnQuit, phase == .connected || phase == .connecting else { return }
        disconnect()
        for _ in 0..<50 where phase != .idle {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func clearPinnedCertificate(_ profileID: UUID) {
        profiles.update(profileID) { $0.serverCertHash = nil }
    }

    func authSessionNeedsForm(_ prompt: AuthFormPrompt) async -> AuthFormResponse? {
        await withCheckedContinuation { continuation in
            formContinuation?.resume(returning: nil)
            formContinuation = continuation
            formPrompt = prompt
            mainWindowRequest += 1
        }
    }

    func authSessionNeedsCertTrust(_ prompt: CertTrustPrompt) async -> CertTrustDecision {
        await withCheckedContinuation { continuation in
            certContinuation?.resume(returning: .reject)
            certContinuation = continuation
            certPrompt = prompt
            mainWindowRequest += 1
        }
    }

    func authSessionDidUpdateToken(_ token: String, profileID: UUID) {
        guard let profile = profiles.profile(id: profileID) else { return }
        try? KeychainStore.save(token, kind: .tokenSecret, profileID: profileID, profileName: profile.name)
    }

    private func runConnect(_ profile: VPNProfile) async {
        do {
            let excludedRoutes = ExcludedRoutes.resolve(
                groupIDs: profile.excludedRouteGroups ?? [],
                groups: routeGroups.allGroups,
                extra: profile.excludedRoutes ?? []
            )
            guard excludedRoutes.count <= SplitRouteFilter.excludedLimit else {
                throw ExcludedRoutesError.tooMany(excludedRoutes.count)
            }
            let secrets = try await Self.loadSecrets(for: profile.id)
            let gateway = GatewayAddress.join(base: GatewayAddress.normalized(profile.gateway), secret: secrets.gateway)
            let proxy = profile.useSystemProxy ? SystemProxy.proxyURL(for: profile.gateway) : nil
            let configuration = AuthSession.Configuration(
                profile: profile,
                gatewayURL: gateway,
                password: profile.savePassword ? secrets.password : nil,
                tokenSecret: secrets.token,
                proxy: proxy,
                verbose: AppSettings.verboseLogging
            )
            let session = AuthSession(configuration: configuration, log: log)
            session.delegate = self
            authSession = session
            log.append("Signing in to \(profile.host) (\(VPNProtocolOption.title(for: profile.protocolName)))")
            let outcome = try await session.run()
            authSession = nil
            if authCancelledByUser {
                throw AuthSession.Failure.cancelled
            }
            persist(outcome, for: profile)

            phase = .connecting
            let request = TunnelRequest(
                sessionID: UUID(),
                profileID: profile.id,
                profileName: profile.name,
                protocolName: profile.protocolName,
                connectURL: outcome.connectURL,
                cookie: outcome.cookie,
                serverCertHash: outcome.serverCertHash,
                reportedOS: profile.reportedOS,
                reconnectTimeout: profile.reconnectTimeout,
                dtlsAttemptPeriod: profile.dtlsAttemptPeriod,
                disableDTLS: profile.disableUDP,
                proxy: proxy,
                caCertPEM: profile.caCertPEM.nilIfBlank,
                clientCertPath: profile.clientCertPath.nilIfBlank,
                clientKeyPath: profile.clientKeyPath.nilIfBlank,
                verboseLogging: AppSettings.verboseLogging,
                excludedRoutes: excludedRoutes.isEmpty ? nil : excludedRoutes
            )
            try request.validate()
            log.append("Signed in, bringing up the tunnel")
            if let error = try await helper.start(request) {
                throw HelperClientError.unavailable(error)
            }
        } catch AuthSession.Failure.cancelled {
            authSession = nil
            log.append("Sign-in cancelled")
            finishIdle(error: nil)
        } catch {
            authSession = nil
            log.append(error.localizedDescription, level: .error)
            finishIdle(error: error.localizedDescription)
        }
    }

    private nonisolated static func loadSecrets(for profileID: UUID) async throws -> (password: String?, token: String?, gateway: String?) {
        try await Task.detached(priority: .userInitiated) {
            (
                try KeychainStore.read(.password, profileID: profileID),
                try KeychainStore.read(.tokenSecret, profileID: profileID),
                try KeychainStore.read(.gatewaySecret, profileID: profileID)
            )
        }.value
    }

    private func persist(_ outcome: AuthSession.Outcome, for profile: VPNProfile) {
        let name = profile.name
        let profileID = profile.id
        profiles.update(profileID) { stored in
            if let username = outcome.username.nilIfBlank { stored.username = username }
            if let group = outcome.groupName.nilIfBlank { stored.groupName = group }
            if let pin = outcome.certHashToPin { stored.serverCertHash = pin }
            stored.savePassword = outcome.savePassword
        }
        let password = outcome.savePassword ? outcome.password : nil
        if outcome.password != nil || !outcome.savePassword {
            Task.detached {
                try? KeychainStore.save(password, kind: .password, profileID: profileID, profileName: name)
            }
        }
    }

    private func cancelAuthentication() {
        authCancelledByUser = true
        authSession?.cancel()
        if let continuation = formContinuation {
            formContinuation = nil
            formPrompt = nil
            continuation.resume(returning: nil)
        }
        if let continuation = certContinuation {
            certContinuation = nil
            certPrompt = nil
            continuation.resume(returning: .reject)
        }
    }

    private func reattach() async {
        do {
            let status = try await helper.status()
            if status.phase != .idle {
                log.append("Found active tunnel “\(status.profileName ?? "?")”")
                apply(status, reattached: true)
            }
        } catch {
            log.append(error.localizedDescription, level: .error)
        }
    }

    private func handle(_ event: HelperEvent) {
        switch event {
        case .log(let level, let message):
            log.append(message, level: LogLevel(rawValue: level) ?? .debug, source: .tunnel)
        case .stats(let newStats):
            stats = newStats
        case .status(let status):
            apply(status, reattached: false)
        }
    }

    private func apply(_ status: TunnelStatus, reattached: Bool) {
        let previousPhase = phase
        tunnelStatus = status
        switch status.phase {
        case .connecting:
            guard previousPhase != .authenticating else { return }
            activeProfileID = status.profileID ?? activeProfileID
            phase = .connecting
        case .connected:
            activeProfileID = status.profileID ?? activeProfileID
            phase = .connected
            guard previousPhase != .connected else { return }
            reconnectAttempts = 0
            startBypassRefresh()
            if !reattached {
                didConnect(status)
            }
        case .disconnecting:
            if previousPhase != .idle { phase = .disconnecting }
        case .idle:
            guard previousPhase == .connecting || previousPhase == .connected || previousPhase == .disconnecting else { return }
            tunnelEnded(status)
        }
    }

    private func didConnect(_ status: TunnelStatus) {
        let profile = activeProfile
        let address = status.info?.ipv4Address ?? status.info?.ipv6Address
        log.append("Connected: \(address ?? "no address") on \(status.info?.interfaceName ?? "?")")
        Notifier.post(String(localized: "VPN connected"), body: [profile?.name, address].compactMap { $0 }.joined(separator: " · "))
        if let banner = status.info?.banner.nilIfBlank, profile?.batchMode != true {
            bannerText = banner
            mainWindowRequest += 1
        } else if profile?.minimizeOnConnect == true {
            hideWindowRequest += 1
        }
    }

    private func tunnelEnded(_ status: TunnelStatus) {
        let profile = activeProfile
        let unexpected = !status.endedByUser && !userRequestedDisconnect
        finishIdle(error: unexpected ? (status.lastError ?? String(localized: "Connection lost")) : nil)
        if unexpected {
            Notifier.post(String(localized: "VPN disconnected"), body: status.lastError ?? String(localized: "Connection lost"))
            scheduleReconnect(profile)
        } else {
            Notifier.post(String(localized: "VPN disconnected"))
        }
    }

    private func scheduleReconnect(_ profile: VPNProfile?) {
        guard let profile, profile.autoReconnect, profile.batchMode, reconnectAttempts < 3 else { return }
        reconnectAttempts += 1
        let attempt = reconnectAttempts
        let delay = Double(attempt * 3)
        log.append("Reconnecting in \(Int(delay)) s (attempt \(attempt) of 3)")
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.connect(profile.id)
        }
    }

    private func finishIdle(error: String?) {
        setStatsPolling(false)
        stopBypassRefresh()
        stats = nil
        phase = .idle
        if error == nil {
            activeProfileID = nil
        }
        lastError = error
        tunnelStatus = TunnelStatus()
    }

    private func helperConnectionLost() {
        guard phase == .connecting || phase == .connected || phase == .disconnecting else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            do {
                let status = try await helper.status()
                apply(status, reattached: false)
            } catch {
                finishIdle(error: String(localized: "Lost connection to the helper"))
            }
        }
    }
}

extension Bundle {
    var appVersion: String {
        let short = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
