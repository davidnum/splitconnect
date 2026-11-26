import Foundation

@MainActor
protocol AuthSessionDelegate: AnyObject {
    func authSessionNeedsForm(_ prompt: AuthFormPrompt) async -> AuthFormResponse?
    func authSessionNeedsCertTrust(_ prompt: CertTrustPrompt) async -> CertTrustDecision
    func authSessionDidUpdateToken(_ token: String, profileID: UUID)
}

final class AuthSession: OpenConnectLogTarget, @unchecked Sendable {
    struct Configuration {
        var profile: VPNProfile
        var gatewayURL: String
        var password: String?
        var tokenSecret: String?
        var proxy: String?
        var verbose: Bool
    }

    struct Outcome {
        var cookie: String
        var connectURL: String
        var serverCertHash: String
        var username: String?
        var password: String?
        var savePassword: Bool
        var groupName: String?
        var certHashToPin: String?
    }

    enum Failure: LocalizedError {
        case cancelled
        case setup(String)
        case rejected(String)

        var errorDescription: String? {
            switch self {
            case .cancelled: String(localized: "Sign-in cancelled")
            case .setup(let message), .rejected(let message): message
            }
        }
    }

    let configuration: Configuration
    weak var delegate: AuthSessionDelegate?
    private let log: LogStore

    private let lock = NSLock()
    private var vpninfo: OpaquePointer?
    private var commandFD: Int32 = -1
    private var cancelled = false
    private var pendingWait: PendingWait?

    private var formCount = 0
    private var emptyFormCount = 0
    private var newGroupCount = 0
    private var passwordRejected = false
    private var usedUsername: String?
    private var usedPassword: String?
    private var savePasswordChoice: Bool
    private var chosenGroup: String?
    private var acceptedCertHash: String?
    private var certHashToPin: String?
    private var lastError: String?

    init(configuration: Configuration, log: LogStore) {
        self.configuration = configuration
        self.log = log
        savePasswordChoice = configuration.profile.savePassword
    }

    func run() async throws -> Outcome {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread { [self] in
                continuation.resume(with: Result { try self.execute() })
            }
            thread.name = "SplitConnect auth"
            thread.stackSize = 4 << 20
            thread.start()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let fd = commandFD
        let wait = pendingWait
        lock.unlock()
        if fd >= 0 {
            _ = sc_send_command(fd, OpenConnect.commandCancel)
        }
        wait?.abandon()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func openConnectLog(level: Int32, message: String) {
        let mapped = LogLevel(rawValue: Int(level)) ?? .debug
        if mapped == .error {
            lastError = message.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        log.post(message, level: mapped, source: .auth)
    }

    private func execute() throws -> Outcome {
        let profile = configuration.profile
        let privdata = Unmanaged.passUnretained(self).toOpaque()
        guard let vpn = sc_vpninfo_new(OpenConnect.userAgent, authValidatePeerCert, authProcessForm, privdata) else {
            throw Failure.setup(String(localized: "Could not initialize libopenconnect"))
        }
        var temporaryFiles: [URL] = []
        lock.lock()
        vpninfo = vpn
        lock.unlock()
        defer {
            lock.lock()
            commandFD = -1
            vpninfo = nil
            lock.unlock()
            openconnect_vpninfo_free(vpn)
            temporaryFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        }

        openconnect_set_loglevel(vpn, configuration.verbose ? Int32(PRG_DEBUG) : Int32(PRG_INFO))
        let fd = openconnect_setup_cmd_pipe(vpn)
        lock.lock()
        commandFD = fd
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled { throw Failure.cancelled }

        guard openconnect_set_protocol(vpn, profile.protocolName) == 0 else {
            throw Failure.setup(String(localized: "Protocol “\(profile.protocolName)” is not supported by this openconnect build"))
        }
        _ = openconnect_set_reported_os(vpn, profile.reportedOS)
        guard openconnect_parse_url(vpn, configuration.gatewayURL) == 0 else {
            throw Failure.setup(String(localized: "Invalid gateway address"))
        }
        openconnect_set_xmlpost(vpn, 1)

        if let pem = profile.caCertPEM.nilIfBlank {
            let url = try Self.writeTemporaryFile(pem, name: "ca.pem")
            temporaryFiles.append(url)
            _ = openconnect_set_cafile(vpn, url.path)
            openconnect_set_system_trust(vpn, 0)
        }
        if let certificate = profile.clientCertPath.nilIfBlank {
            let key = profile.clientKeyPath.nilIfBlank
            let status = withOptionalCString(key) { openconnect_set_client_cert(vpn, certificate, $0) }
            guard status == 0 else { throw Failure.setup(String(localized: "Could not load the client certificate")) }
        }
        if let proxy = configuration.proxy {
            guard openconnect_set_http_proxy(vpn, proxy) == 0 else {
                throw Failure.setup(String(localized: "Invalid system proxy: \(proxy)"))
            }
            log.post("Using proxy \(proxy)", source: .auth)
        }
        if profile.tokenMode != .none, let secret = configuration.tokenSecret.nilIfBlank {
            let mode: oc_token_mode_t = switch profile.tokenMode {
            case .totp: OC_TOKEN_MODE_TOTP
            case .hotp: OC_TOKEN_MODE_HOTP
            case .stoken: OC_TOKEN_MODE_STOKEN
            case .none: OC_TOKEN_MODE_NONE
            }
            if profile.tokenMode == .hotp {
                _ = openconnect_set_token_callbacks(vpn, privdata, authLockToken, authUnlockToken)
            }
            guard openconnect_set_token_mode(vpn, mode, secret) == 0 else {
                throw Failure.setup(String(localized: "The OTP secret does not fit the \(profile.tokenMode.title) mode"))
            }
        }

        let result = openconnect_obtain_cookie(vpn)
        if isCancelled { throw Failure.cancelled }
        guard result == 0, let cookie = OpenConnect.string(openconnect_get_cookie(vpn)) else {
            if result == 1 { throw Failure.cancelled }
            throw Failure.rejected(lastError ?? String(localized: "Sign-in failed (code \(result))"))
        }
        let connectURL = OpenConnect.string(openconnect_get_connect_url(vpn)) ?? GatewayAddress.split(configuration.gatewayURL).base
        guard let hash = OpenConnect.string(openconnect_get_peer_cert_hash(vpn)) else {
            throw Failure.rejected(String(localized: "Could not get the server certificate fingerprint"))
        }
        return Outcome(
            cookie: cookie,
            connectURL: connectURL,
            serverCertHash: hash,
            username: usedUsername,
            password: usedPassword,
            savePassword: savePasswordChoice,
            groupName: chosenGroup,
            certHashToPin: certHashToPin
        )
    }

    fileprivate func validatePeerCert(reason: String) -> Int32 {
        lock.lock()
        let vpn = vpninfo
        lock.unlock()
        guard let vpn else { return 1 }
        let profile = configuration.profile

        if let pinned = profile.serverCertHash.nilIfBlank, openconnect_check_peer_cert_hash(vpn, pinned) == 0 {
            return 0
        }
        if let acceptedCertHash, openconnect_check_peer_cert_hash(vpn, acceptedCertHash) == 0 {
            return 0
        }

        let hash = OpenConnect.string(openconnect_get_peer_cert_hash(vpn)) ?? "?"
        var details = ""
        if let raw = openconnect_get_peer_cert_details(vpn) {
            details = String(cString: raw)
            openconnect_free_cert_info(vpn, raw)
        }
        let prompt = CertTrustPrompt(
            profileName: profile.name,
            host: profile.host,
            reason: reason,
            hash: hash,
            details: details,
            isKeyChange: profile.serverCertHash.nilIfBlank != nil
        )
        let decision = waitOnMain(fallback: CertTrustDecision.reject) { [weak self] in
            await self?.delegate?.authSessionNeedsCertTrust(prompt) ?? .reject
        }
        switch decision {
        case .reject:
            lastError = String(localized: "Server certificate rejected: \(reason)")
            return 1
        case .trustOnce:
            acceptedCertHash = hash
            return 0
        case .trustAlways:
            acceptedCertHash = hash
            certHashToPin = hash
            return 0
        }
    }

    fileprivate func processForm(_ formPointer: UnsafeMutablePointer<oc_auth_form>) -> Int32 {
        formCount += 1
        let form = formPointer.pointee
        let profile = configuration.profile
        let banner = OpenConnect.string(form.banner)
        let message = OpenConnect.string(form.message)
        let error = OpenConnect.string(form.error)
        if let banner { log.post("Banner: \(banner)", source: .auth) }
        if let message { log.post(message, source: .auth) }
        if let error {
            log.post(error, level: .error, source: .auth)
            lastError = error
            if formCount > 1 { passwordRejected = true }
        }

        var groupChoices: [AuthChoice] = []
        var groupNeedsChoice = false
        var groupOption: UnsafeMutablePointer<oc_form_opt>?
        if let select = form.authgroup_opt {
            let option = UnsafeMutableRawPointer(select).assumingMemoryBound(to: oc_form_opt.self)
            groupOption = option
            groupChoices = Self.choices(of: select)
            let currentIndex = Int(form.authgroup_selection)
            if let desired = desiredGroupIndex(groupChoices) {
                chosenGroup = groupChoices[desired].name
                _ = openconnect_set_option_value(option, groupChoices[desired].name)
                if desired != currentIndex, newGroupCount < 3 {
                    newGroupCount += 1
                    return OC_FORM_RESULT_NEWGROUP
                }
            } else if groupChoices.count > 1 {
                groupNeedsChoice = true
            }
        }

        var fields: [AuthField] = []
        var pointers: [String: UnsafeMutablePointer<oc_form_opt>] = [:]
        var cursor = form.opts
        while let current = cursor {
            cursor = current.pointee.next
            if current == groupOption { continue }
            let option = current.pointee
            if option.flags & UInt32(OC_FORM_OPT_IGNORE) != 0 { continue }
            let name = OpenConnect.string(option.name) ?? "field\(fields.count)"
            let label = OpenConnect.string(option.label)?.trimmingCharacters(in: CharacterSet(charactersIn: ": ")) ?? name
            switch option.type {
            case OC_FORM_OPT_TEXT:
                var value = ""
                if Self.isUsernameField(name) {
                    value = usedUsername ?? profile.username
                }
                fields.append(AuthField(name: name, label: label, kind: .text, value: value))
            case OC_FORM_OPT_PASSWORD:
                var value = ""
                if Self.isPasswordField(name), !passwordRejected {
                    value = usedPassword ?? configuration.password ?? ""
                }
                fields.append(AuthField(name: name, label: label, kind: .password, value: value))
            case OC_FORM_OPT_SELECT:
                let select = UnsafeMutableRawPointer(current).assumingMemoryBound(to: oc_form_opt_select.self)
                let choices = Self.choices(of: select)
                let value = OpenConnect.string(option._value) ?? choices.first?.name ?? ""
                fields.append(AuthField(name: name, label: label, kind: .select(choices), value: value))
            case OC_FORM_OPT_TOKEN:
                if profile.tokenMode != .none { continue }
                fields.append(AuthField(name: name, label: label, kind: .text, value: ""))
            case OC_FORM_OPT_SSO_TOKEN, OC_FORM_OPT_SSO_USER:
                lastError = String(localized: "The server requires SSO/SAML sign-in, which is not supported yet")
                return OC_FORM_RESULT_ERR
            default:
                continue
            }
            pointers[name] = current
        }

        if fields.isEmpty && !groupNeedsChoice {
            emptyFormCount += 1
            return emptyFormCount > 2 ? OC_FORM_RESULT_CANCELLED : OC_FORM_RESULT_OK
        }

        var values = Dictionary(fields.map { ($0.name, $0.value) }, uniquingKeysWith: { first, _ in first })
        let allFilled = fields.allSatisfy { !$0.value.isEmpty }
        let canSubmitSilently = profile.batchMode && allFilled && !groupNeedsChoice && error == nil
        if !canSubmitSilently {
            let offersSaving = fields.contains { $0.kind == .password && Self.isPasswordField($0.name) }
            let prompt = AuthFormPrompt(
                profileName: profile.name,
                banner: banner,
                message: message,
                error: error ?? (passwordRejected ? String(localized: "Incorrect username or password") : nil),
                fields: fields,
                groupChoices: groupChoices.count > 1 ? groupChoices : [],
                selectedGroup: chosenGroup ?? groupChoices.first?.name,
                offersPasswordSaving: offersSaving,
                savePassword: savePasswordChoice
            )
            let response = waitOnMain(fallback: AuthFormResponse?.none) { [weak self] in
                await self?.delegate?.authSessionNeedsForm(prompt) ?? nil
            }
            guard let response, !isCancelled else { return OC_FORM_RESULT_CANCELLED }
            values = response.values
            savePasswordChoice = response.savePassword
            if let group = response.selectedGroup, group != chosenGroup, let groupOption,
               let index = groupChoices.firstIndex(where: { $0.name == group }) {
                chosenGroup = group
                _ = openconnect_set_option_value(groupOption, group)
                if index != Int(form.authgroup_selection) {
                    newGroupCount += 1
                    return OC_FORM_RESULT_NEWGROUP
                }
            }
        }

        for field in fields {
            guard let pointer = pointers[field.name] else { continue }
            let value = values[field.name] ?? ""
            _ = openconnect_set_option_value(pointer, value)
            if field.kind == .text, Self.isUsernameField(field.name) { usedUsername = value }
            if field.kind == .password, Self.isPasswordField(field.name) { usedPassword = value }
        }
        return OC_FORM_RESULT_OK
    }

    fileprivate func tokenUpdated(_ token: String) {
        let profileID = configuration.profile.id
        Task { @MainActor [weak self] in
            self?.delegate?.authSessionDidUpdateToken(token, profileID: profileID)
        }
    }

    private func desiredGroupIndex(_ choices: [AuthChoice]) -> Int? {
        if choices.count == 1 { return 0 }
        if let chosenGroup, let index = choices.firstIndex(where: { $0.name == chosenGroup }) { return index }
        guard let stored = configuration.profile.groupName.nilIfBlank else { return nil }
        return choices.firstIndex {
            $0.name.caseInsensitiveCompare(stored) == .orderedSame || $0.label.caseInsensitiveCompare(stored) == .orderedSame
        }
    }

    private func waitOnMain<T>(fallback: T, _ body: @escaping @MainActor () async -> T) -> T {
        let wait = ValueWait(fallback: fallback)
        lock.lock()
        if cancelled {
            lock.unlock()
            return fallback
        }
        pendingWait = wait
        lock.unlock()
        Task { @MainActor in
            wait.fulfill(await body())
        }
        let value = wait.wait()
        lock.lock()
        pendingWait = nil
        lock.unlock()
        return value
    }

    private static func choices(of select: UnsafeMutablePointer<oc_form_opt_select>) -> [AuthChoice] {
        let count = Int(select.pointee.nr_choices)
        guard count > 0, let list = select.pointee.choices else { return [] }
        return (0..<count).compactMap { index in
            guard let choice = list[index] else { return nil }
            let name = OpenConnect.string(choice.pointee.name) ?? ""
            let label = OpenConnect.string(choice.pointee.label) ?? name
            return AuthChoice(name: name, label: label)
        }
    }

    private static func isUsernameField(_ name: String) -> Bool {
        ["username", "user", "login", "uname"].contains(name.lowercased())
    }

    private static func isPasswordField(_ name: String) -> Bool {
        ["password", "passwd", "pass"].contains(name.lowercased())
    }

    private static func writeTemporaryFile(_ contents: String, name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("splitconnect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data(contents.utf8), attributes: [.posixPermissions: 0o600])
        return url
    }
}

private protocol PendingWait: AnyObject {
    func abandon()
}

private final class ValueWait<T>: PendingWait, @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var value: T
    private var done = false

    init(fallback: T) {
        value = fallback
    }

    func fulfill(_ newValue: T) {
        lock.lock()
        guard !done else {
            lock.unlock()
            return
        }
        done = true
        value = newValue
        lock.unlock()
        semaphore.signal()
    }

    func abandon() {
        lock.lock()
        guard !done else {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        semaphore.signal()
    }

    func wait() -> T {
        semaphore.wait()
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private func session(from privdata: UnsafeMutableRawPointer?) -> AuthSession? {
    guard let privdata else { return nil }
    return Unmanaged<AuthSession>.fromOpaque(privdata).takeUnretainedValue()
}

private let authValidatePeerCert: openconnect_validate_peer_cert_vfn = { privdata, reason in
    session(from: privdata)?.validatePeerCert(reason: reason.map { String(cString: $0) } ?? String(localized: "unknown reason")) ?? 1
}

private let authProcessForm: openconnect_process_auth_form_vfn = { privdata, form in
    guard let form, let session = session(from: privdata) else { return OC_FORM_RESULT_ERR }
    return session.processForm(form)
}

private let authLockToken: openconnect_lock_token_vfn = { _ in 0 }

private let authUnlockToken: openconnect_unlock_token_vfn = { tokdata, newToken in
    if let newToken, let session = session(from: tokdata) {
        session.tokenUpdated(String(cString: newToken))
    }
    return 0
}
