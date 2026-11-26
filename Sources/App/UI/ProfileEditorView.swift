import Security
import SwiftUI
import UniformTypeIdentifiers

struct ProfileEditorView: View {
    let isNew: Bool
    let onClose: () -> Void

    @Environment(ProfileStore.self) private var profiles
    @Environment(VPNController.self) private var controller
    @Environment(RouteGroupStore.self) private var routeGroups
    @Environment(\.openSettings) private var openSettings
    @AppStorage(AppSettingsKey.selectedProfileID) private var selectedIDString = ""
    @AppStorage(AppSettingsKey.settingsTab) private var settingsTab = SettingsTab.general.rawValue

    @State private var profile: VPNProfile
    @State private var gatewayText: String
    @State private var password = ""
    @State private var tokenSecret = ""
    @State private var showPassword = false
    @State private var nameEdited: Bool
    @State private var showAdvanced = false
    @State private var secretsLoaded: Bool
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var isImporting = false
    @State private var importTarget = ImportTarget.caCertificate
    @State private var excludedRoutesText: String
    @State private var selectedRouteGroups: Set<String>
    @State private var showExtraRoutes: Bool
    @State private var editingGroup: RouteGroupEditing?

    init(profile: VPNProfile?, onClose: @escaping () -> Void) {
        self.isNew = profile == nil
        self.onClose = onClose
        _profile = State(initialValue: profile ?? VPNProfile())
        _gatewayText = State(initialValue: profile?.gateway ?? "")
        _nameEdited = State(initialValue: profile != nil)
        _secretsLoaded = State(initialValue: profile == nil)
        _excludedRoutesText = State(initialValue: ((profile?.excludedRoutes ?? []) + (profile?.excludedDomains ?? [])).joined(separator: "\n"))
        _selectedRouteGroups = State(initialValue: Set(profile?.excludedRouteGroups ?? []))
        _showExtraRoutes = State(initialValue: !(profile?.excludedRoutes ?? []).isEmpty || !(profile?.excludedDomains ?? []).isEmpty)
    }

    private var trimmedName: String { profile.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var nameTaken: Bool { profiles.isNameTaken(trimmedName, excluding: profile.id) }

    private var isValid: Bool {
        !trimmedName.isEmpty && !nameTaken && !gatewayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && parsedExtraRoutes.invalid.isEmpty && resolvedExcludedRoutes.count <= SplitRouteFilter.excludedLimit
            && resolvedExcludedDomains.count <= ExcludedRoutes.domainLimit
    }

    private var parsedExtraRoutes: ExcludedRoutes.Parsed {
        ExcludedRoutes.parse(excludedRoutesText)
    }

    private var resolvedExcludedDomains: [String] {
        ExcludedRoutes.resolveDomains(
            groupIDs: Array(selectedRouteGroups),
            groups: routeGroups.allGroups,
            extra: parsedExtraRoutes.domains
        )
    }

    private var resolvedExcludedRoutes: [String] {
        ExcludedRoutes.resolve(
            groupIDs: Array(selectedRouteGroups),
            groups: routeGroups.allGroups,
            extra: parsedExtraRoutes.networks
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                basicSection
                behaviorSection
                if isNew && !showAdvanced {
                    Section {
                        Button {
                            withAnimation { showAdvanced = true }
                        } label: {
                            HStack {
                                Text("Advanced")
                                Spacer()
                                Image(systemName: "chevron.down")
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } footer: {
                        Text("One-time password, certificates, and network settings")
                    }
                } else {
                    tokenSection
                    certificateSection
                    networkSection
                    excludedRoutesSection
                }
            }
            .formStyle(.grouped)
            .disabled(isSaving)

            Divider()

            HStack {
                if isNew {
                    Button("Save and Connect") {
                        save(connectAfter: true)
                    }
                    .disabled(!isValid || isSaving || controller.isBusy)
                }
                if isSaving {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Cancel") {
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
                Button("Save") {
                    save(connectAfter: false)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid || isSaving || !secretsLoaded)
            }
            .padding()
        }
        .frame(minWidth: 540, idealWidth: 580, minHeight: 480, idealHeight: 680)
        .navigationTitle(isNew ? String(localized: "New Profile") : String(localized: "Profile “\(profile.name)”"))
        .fileImporter(isPresented: $isImporting, allowedContentTypes: importTarget.contentTypes) { result in
            handleImport(result, target: importTarget)
        }
        .sheet(item: $editingGroup) { item in
            RouteGroupEditor(editing: item) { group in
                selectedRouteGroups.insert(group.id)
            }
        }
        .alert("Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .task {
            await loadSecrets()
        }
        .onChange(of: gatewayText) { _, newValue in
            guard !nameEdited, let host = GatewayAddress.host(of: newValue) else { return }
            profile.name = host
        }
    }

    private var basicSection: some View {
        Section {
            TextField("Name", text: Binding(
                get: { profile.name },
                set: { profile.name = $0; nameEdited = true }
            ))
            TextField("Gateway address", text: $gatewayText, prompt: Text("https://vpn.example.com[:443]/[group]"))
                .textContentType(.URL)
                .autocorrectionDisabled()
            Picker("Protocol", selection: $profile.protocolName) {
                ForEach(VPNProtocolOption.all) { option in
                    Text(option.title).tag(option.name)
                }
                if !VPNProtocolOption.all.contains(where: { $0.name == profile.protocolName }) {
                    Text(profile.protocolName).tag(profile.protocolName)
                }
            }
            TextField("Username", text: $profile.username)
                .textContentType(.username)
                .autocorrectionDisabled()
            LabeledContent("Password") {
                HStack(spacing: 6) {
                    Group {
                        if showPassword {
                            TextField("Password", text: $password)
                        } else {
                            SecureField("Password", text: $password)
                        }
                    }
                    .labelsHidden()
                    .textContentType(.password)
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(showPassword ? String(localized: "Hide password") : String(localized: "Show password"))
                }
            }
            .disabled(!profile.savePassword)
            Toggle("Store password in Keychain", isOn: $profile.savePassword)
            TextField("Group", text: $profile.groupName, prompt: Text("optional"))
                .autocorrectionDisabled()
        } header: {
            Text("General")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if nameTaken {
                    Label("A profile with this name already exists", systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                }
                Text("The part of the address after “?” is stored in Keychain")
            }
        }
    }

    private var behaviorSection: some View {
        Section("Behavior") {
            Toggle("Sign in automatically without the form", isOn: $profile.batchMode)
            Toggle("Reconnect after a dropped connection", isOn: $profile.autoReconnect)
            Toggle("Connect at launch", isOn: $profile.connectOnLaunch)
            Toggle("Hide the window after connecting", isOn: $profile.minimizeOnConnect)
        }
    }

    private var tokenSection: some View {
        Section {
            Picker("Mode", selection: $profile.tokenMode) {
                ForEach(TokenMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            if profile.tokenMode != .none {
                SecureField("Secret", text: $tokenSecret)
            }
        } header: {
            Text("One-time password")
        } footer: {
            if profile.tokenMode != .none {
                Text("hex (0x…) or base32:…")
            }
        }
    }

    private var certificateSection: some View {
        Section {
            LabeledContent("Root certificate (CA)") {
                fileRow(
                    title: profile.caCertPEM == nil ? nil : (profile.caCertFileName ?? String(localized: "Loaded")),
                    target: .caCertificate
                ) {
                    profile.caCertPEM = nil
                    profile.caCertFileName = nil
                }
            }
            LabeledContent("Server certificate") {
                HStack(spacing: 8) {
                    if let hash = profile.serverCertHash.nilIfBlank {
                        Text(hash)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .help(hash)
                    } else {
                        Text("Not pinned — system validation is used")
                            .foregroundStyle(.secondary)
                    }
                    Button("Reset") {
                        profile.serverCertHash = nil
                    }
                    .disabled(profile.serverCertHash == nil)
                }
            }
            LabeledContent("Client certificate") {
                fileRow(title: displayPath(profile.clientCertPath), target: .clientCertificate) {
                    profile.clientCertPath = nil
                }
            }
            LabeledContent("Private key") {
                fileRow(title: displayPath(profile.clientKeyPath), target: .clientKey) {
                    profile.clientKeyPath = nil
                }
            }
        } header: {
            Text("Certificates")
        } footer: {
            Text("For PKCS#12 (.p12, .pfx), only the client certificate is needed. Certificate and key files must be in your home folder.")
        }
    }

    private var networkSection: some View {
        Section("Network") {
            Toggle("Disable UDP (DTLS)", isOn: $profile.disableUDP)
            TextField("DTLS retry period, s", value: $profile.dtlsAttemptPeriod, format: .number)
                .disabled(profile.disableUDP)
            TextField("Reconnect timeout, s", value: $profile.reconnectTimeout, format: .number)
            Toggle("System proxy", isOn: $profile.useSystemProxy)
            Picker("OS reported to server", selection: $profile.reportedOS) {
                ForEach(reportedOSOptions, id: \.value) { option in
                    Text(option.title).tag(option.value)
                }
            }
        }
    }

    private var excludedRoutesSection: some View {
        Section {
            ForEach(routeGroups.allGroups) { group in
                Toggle(isOn: routeGroupBinding(group.id)) {
                    Text(group.name)
                    Text(group.isBuiltIn
                        ? String(localized: "\(group.summary) · built-in")
                        : group.summary)
                }
            }
            HStack {
                Button("New Group…") { editingGroup = .create() }
                Spacer()
                Button("Manage Groups…") {
                    settingsTab = SettingsTab.networks.rawValue
                    openSettings()
                }
            }
            DisclosureGroup("Extra networks for this profile", isExpanded: $showExtraRoutes) {
                TextEditor(text: $excludedRoutesText)
                    .font(.body.monospaced())
                    .frame(minHeight: 70)
            }
        } header: {
            Text("Bypass Networks")
        } footer: {
            if !parsedExtraRoutes.invalid.isEmpty {
                Text("Not an IPv4 network or domain: \(parsedExtraRoutes.invalid.prefix(3).joined(separator: ", "))")
                    .foregroundStyle(.red)
            } else if resolvedExcludedRoutes.count > SplitRouteFilter.excludedLimit {
                Text("No more than \(SplitRouteFilter.excludedLimit) networks, currently \(resolvedExcludedRoutes.count)")
                    .foregroundStyle(.red)
            } else if resolvedExcludedDomains.count > ExcludedRoutes.domainLimit {
                Text("No more than \(ExcludedRoutes.domainLimit) domains").foregroundStyle(.red)
            } else if resolvedExcludedRoutes.isEmpty && resolvedExcludedDomains.isEmpty {
                Text("Routes from the server to the selected networks are not added to the tunnel, so traffic to them goes the usual way.")
            } else {
                Text("Bypass: \(RouteGroup(id: "", name: "", networks: resolvedExcludedRoutes, domains: resolvedExcludedDomains).summary). Networks and addresses of domains go around the tunnel. One network, address or domain per line.")
            }
        }
    }

    private func routeGroupBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { selectedRouteGroups.contains(id) },
            set: { isOn in
                if isOn { selectedRouteGroups.insert(id) } else { selectedRouteGroups.remove(id) }
            }
        )
    }

    private var reportedOSOptions: [(value: String, title: String)] {
        var options: [(value: String, title: String)] = [
            ("mac-intel", "macOS"),
            ("win", "Windows"),
            ("linux-64", String(localized: "Linux (64-bit)")),
            ("linux", "Linux"),
        ]
        if !options.contains(where: { $0.value == profile.reportedOS }) {
            options.append((profile.reportedOS, profile.reportedOS))
        }
        return options
    }

    private func fileRow(title: String?, target: ImportTarget, clear: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title ?? String(localized: "Not set"))
                .foregroundStyle(title == nil ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(title ?? "")
            Button("Choose…") {
                importTarget = target
                isImporting = true
            }
            if title != nil {
                Button {
                    clear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Clear")
            }
        }
    }

    private func displayPath(_ path: String?) -> String? {
        guard let path = path.nilIfBlank else { return nil }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    private func loadSecrets() async {
        guard !isNew, !secretsLoaded else { return }
        let id = profile.id
        do {
            let secrets = try await Task.detached(priority: .userInitiated) {
                (
                    password: try KeychainStore.read(.password, profileID: id),
                    token: try KeychainStore.read(.tokenSecret, profileID: id),
                    gateway: try KeychainStore.read(.gatewaySecret, profileID: id)
                )
            }.value
            password = secrets.password ?? ""
            tokenSecret = secrets.token ?? ""
            gatewayText = GatewayAddress.join(base: profile.gateway, secret: secrets.gateway)
            secretsLoaded = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleImport(_ result: Result<URL, Error>, target: ImportTarget) {
        do {
            let url = try result.get()
            switch target {
            case .caCertificate:
                profile.caCertPEM = try Self.readCertificatePEM(at: url)
                profile.caCertFileName = url.lastPathComponent
            case .clientCertificate:
                profile.clientCertPath = url.path
            case .clientKey:
                profile.clientKeyPath = url.path
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func readCertificatePEM(at url: URL) throws -> String {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard data.count <= 200_000 else { throw EditorError.message(String(localized: "The certificate file is too large")) }
        if let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN CERTIFICATE-----") {
            return text
        }
        guard SecCertificateCreateWithData(nil, data as CFData) != nil else {
            throw EditorError.message(String(localized: "The file doesn’t look like an X.509 certificate in PEM or DER format"))
        }
        let body = data.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE-----\n\(body)\n-----END CERTIFICATE-----\n"
    }

    private func save(connectAfter: Bool) {
        let parts = GatewayAddress.split(gatewayText)
        var updated = profile
        updated.name = trimmedName
        updated.gateway = parts.base
        updated.dtlsAttemptPeriod = min(max(updated.dtlsAttemptPeriod, 0), 3_600)
        updated.reconnectTimeout = min(max(updated.reconnectTimeout, 0), 86_400)
        let extraRoutes = parsedExtraRoutes.networks
        updated.excludedRoutes = extraRoutes.isEmpty ? nil : extraRoutes
        let extraDomains = parsedExtraRoutes.domains
        updated.excludedDomains = extraDomains.isEmpty ? nil : extraDomains
        let groupIDs = routeGroups.allGroups.map(\.id).filter(selectedRouteGroups.contains)
        updated.excludedRouteGroups = groupIDs.isEmpty ? nil : groupIDs
        let id = updated.id
        let name = updated.name
        let gatewaySecret = parts.secret
        let passwordToSave = updated.savePassword ? password : nil
        let tokenToSave = updated.tokenMode != .none ? tokenSecret : nil
        isSaving = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try KeychainStore.save(gatewaySecret, kind: .gatewaySecret, profileID: id, profileName: name)
                    try KeychainStore.save(passwordToSave, kind: .password, profileID: id, profileName: name)
                    try KeychainStore.save(tokenToSave, kind: .tokenSecret, profileID: id, profileName: name)
                }.value
                profiles.upsert(updated)
                if isNew {
                    selectedIDString = id.uuidString
                }
                isSaving = false
                onClose()
                if connectAfter {
                    controller.connect(id)
                }
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

private enum ImportTarget {
    case caCertificate
    case clientCertificate
    case clientKey

    var contentTypes: [UTType] {
        let extensions: [String]
        var types: [UTType]
        switch self {
        case .caCertificate:
            extensions = ["pem", "crt", "cer", "der"]
            types = [.x509Certificate]
        case .clientCertificate, .clientKey:
            extensions = ["pem", "crt", "p12", "pfx", "key"]
            types = [.x509Certificate, .pkcs12]
        }
        types += extensions.compactMap { UTType(filenameExtension: $0) }
        return types
    }
}

private enum EditorError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        }
    }
}
