import SwiftUI

struct AuthFormSheet: View {
    let prompt: AuthFormPrompt
    let onSubmit: (AuthFormResponse?) -> Void

    @State private var values: [String: String]
    @State private var selectedGroup: String
    @State private var savePassword: Bool
    @FocusState private var focusedField: String?

    init(prompt: AuthFormPrompt, onSubmit: @escaping (AuthFormResponse?) -> Void) {
        self.prompt = prompt
        self.onSubmit = onSubmit
        var initial: [String: String] = [:]
        for field in prompt.fields where initial[field.name] == nil {
            if case .select(let choices) = field.kind, field.value.isEmpty {
                initial[field.name] = choices.first?.name ?? ""
            } else {
                initial[field.name] = field.value
            }
        }
        _values = State(initialValue: initial)
        _selectedGroup = State(initialValue: prompt.selectedGroup ?? prompt.groupChoices.first?.name ?? "")
        _savePassword = State(initialValue: prompt.savePassword)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Sign In — \(prompt.profileName)", systemImage: "person.badge.key")
                            .font(.title3.bold())
                        if let banner = prompt.banner.nilIfBlank {
                            ScrollView {
                                Text(banner)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 120)
                        }
                        if let message = prompt.message.nilIfBlank {
                            Text(message)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        if let error = prompt.error.nilIfBlank {
                            Label(error, systemImage: "exclamationmark.circle.fill")
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                        }
                    }
                }

                Section {
                    if !prompt.groupChoices.isEmpty {
                        Picker("Group", selection: $selectedGroup) {
                            ForEach(prompt.groupChoices) { choice in
                                Text(choice.label).tag(choice.name)
                            }
                        }
                    }
                    ForEach(prompt.fields) { field in
                        fieldView(field)
                    }
                    if prompt.offersPasswordSaving {
                        Toggle("Save password in Keychain", isOn: $savePassword)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") {
                    onSubmit(nil)
                }
                .keyboardShortcut(.cancelAction)
                Button("Sign In") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 460)
        .frame(minHeight: 260, idealHeight: 380)
        .onAppear {
            let editable = prompt.fields.filter { field in
                if case .select = field.kind { return false }
                return true
            }
            let target = editable.first { (values[$0.name] ?? "").isEmpty } ?? editable.first
            Task { @MainActor in
                focusedField = target?.name
            }
        }
    }

    @ViewBuilder
    private func fieldView(_ field: AuthField) -> some View {
        switch field.kind {
        case .text:
            TextField(field.label, text: binding(for: field.name))
                .focused($focusedField, equals: field.name)
        case .password:
            SecureField(field.label, text: binding(for: field.name))
                .focused($focusedField, equals: field.name)
        case .select(let choices):
            Picker(field.label, selection: binding(for: field.name)) {
                ForEach(choices) { choice in
                    Text(choice.label).tag(choice.name)
                }
            }
        }
    }

    private func binding(for name: String) -> Binding<String> {
        Binding(
            get: { values[name] ?? "" },
            set: { values[name] = $0 }
        )
    }

    private func submit() {
        onSubmit(AuthFormResponse(
            values: values,
            selectedGroup: prompt.groupChoices.isEmpty ? prompt.selectedGroup : selectedGroup.nilIfBlank,
            savePassword: savePassword
        ))
    }
}

struct CertTrustSheet: View {
    let prompt: CertTrustPrompt
    let onDecision: (CertTrustDecision) -> Void

    @State private var showDetails = false

    private var tint: Color { prompt.isKeyChange ? .red : .orange }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: prompt.isKeyChange ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(tint)
                    .symbolRenderingMode(.hierarchical)
                VStack(alignment: .leading, spacing: 6) {
                    Text(prompt.isKeyChange ? String(localized: "Server certificate changed!") : String(localized: "Server certificate failed verification"))
                        .font(.title3.bold())
                        .foregroundStyle(prompt.isKeyChange ? Color.red : Color.primary)
                    Text("\(prompt.profileName) · \(prompt.host)")
                        .foregroundStyle(.secondary)
                    if prompt.isKeyChange {
                        Text("The server presented a different certificate than the one remembered earlier. This may indicate that the connection is being intercepted. Continue only if the administrator has announced a certificate replacement.")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(prompt.isKeyChange ? 12 : 0)
            .background {
                if prompt.isKeyChange {
                    RoundedRectangle(cornerRadius: 10).fill(.red.opacity(0.1))
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow(alignment: .firstTextBaseline) {
                    Text("Reason").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(prompt.reason).fixedSize(horizontal: false, vertical: true)
                }
                GridRow(alignment: .firstTextBaseline) {
                    Text("Fingerprint").foregroundStyle(.secondary)
                    Text(prompt.hash)
                        .font(.callout.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)

            if !prompt.details.isEmpty {
                DisclosureGroup("Details", isExpanded: $showDetails) {
                    ScrollView([.vertical, .horizontal]) {
                        Text(prompt.details)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(height: 200)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                }
            }

            HStack {
                Button("Reject") {
                    onDecision(.reject)
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Trust Once") {
                    onDecision(.trustOnce)
                }
                Button("Trust and Remember") {
                    onDecision(.trustAlways)
                }
            }
        }
        .padding(20)
        .frame(width: 540)
    }
}

struct ServerBannerSheet: View {
    let text: String

    @Environment(VPNController.self) private var controller

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Server message", systemImage: "text.bubble")
                .font(.title3.bold())
            ScrollView {
                Text(text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(minHeight: 120, maxHeight: 320)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Disconnect") {
                    controller.bannerText = nil
                    controller.disconnect()
                }
                Spacer()
                Button("Accept") {
                    controller.bannerText = nil
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}

struct HelperInstallSheet: View {
    @Environment(VPNController.self) private var controller

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "gearshape.2.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 6) {
                    Text(controller.helperState == .outdated ? String(localized: "The helper needs to be updated") : String(localized: "Helper required"))
                        .font(.title3.bold())
                    Text(controller.helperState == .outdated
                        ? String(localized: "An outdated version or a helper from a different SplitConnect build is installed.")
                        : String(localized: "The SplitConnect helper is not installed."))
                        .foregroundStyle(.secondary)
                }
            }
            Text("SplitConnect needs a helper to create the VPN tunnel. It is installed once with an administrator password, runs as root via launchd and accepts commands only from the app with this signature.")
                .fixedSize(horizontal: false, vertical: true)
            if let error = controller.lastError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                if controller.isInstallingHelper {
                    ProgressView()
                        .controlSize(.small)
                    Text("Installing…")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    controller.dismissHelperPrompt()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(controller.isInstallingHelper)
                Button("Install") {
                    Task { await controller.installHelper() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(controller.isInstallingHelper)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
