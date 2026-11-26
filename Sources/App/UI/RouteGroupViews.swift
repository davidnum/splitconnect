import SwiftUI

struct RouteGroupEditing: Identifiable {
    enum Mode {
        case create
        case edit
        case view
    }

    let id = UUID()
    var group: RouteGroup
    var mode: Mode

    static func create(networks: [String] = [], domains: [String] = [], name: String = "") -> RouteGroupEditing {
        RouteGroupEditing(group: RouteGroup(id: UUID().uuidString, name: name, networks: networks, domains: domains.isEmpty ? nil : domains), mode: .create)
    }
}

struct RouteGroupEditor: View {
    let editing: RouteGroupEditing
    var onSave: (RouteGroup) -> Void = { _ in }

    @Environment(RouteGroupStore.self) private var groups
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var text: String

    init(editing: RouteGroupEditing, onSave: @escaping (RouteGroup) -> Void = { _ in }) {
        self.editing = editing
        self.onSave = onSave
        _name = State(initialValue: editing.group.name)
        _text = State(initialValue: editing.group.entries.joined(separator: "\n"))
    }

    private var isReadOnly: Bool { editing.mode == .view }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsed: ExcludedRoutes.Parsed { ExcludedRoutes.parse(text) }
    private var nameTaken: Bool { groups.isNameTaken(trimmedName, excluding: editing.group.id) }

    private var isValid: Bool {
        !trimmedName.isEmpty && !nameTaken && parsed.invalid.isEmpty && !parsed.entries.isEmpty
            && parsed.networks.count <= SplitRouteFilter.excludedLimit && parsed.domains.count <= ExcludedRoutes.domainLimit
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("For example, Office or Telegram"))
                        .disabled(isReadOnly)
                } footer: {
                    if nameTaken {
                        Text("A group with this name already exists").foregroundStyle(.red)
                    }
                }
                Section {
                    TextEditor(text: $text)
                        .font(.body.monospaced())
                        .frame(minHeight: 180)
                        .disabled(isReadOnly)
                } header: {
                    Text("Networks")
                } footer: {
                    if !parsed.invalid.isEmpty {
                        Text("Not an IPv4 network or domain: \(parsed.invalid.prefix(3).joined(separator: ", "))").foregroundStyle(.red)
                    } else if parsed.networks.count > SplitRouteFilter.excludedLimit {
                        Text("No more than \(SplitRouteFilter.excludedLimit) networks").foregroundStyle(.red)
                    } else if parsed.domains.count > ExcludedRoutes.domainLimit {
                        Text("No more than \(ExcludedRoutes.domainLimit) domains").foregroundStyle(.red)
                    } else if isReadOnly {
                        Text("A built-in group can’t be changed. Make a copy instead.")
                    } else {
                        Text("One network, address or domain per line, for example 104.16.0.0/13, 1.2.3.4 or chatgpt.com. Currently: \(RouteGroup(id: "", name: "", networks: parsed.networks, domains: parsed.domains).summary).")
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                if isReadOnly {
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Save") { save() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!isValid)
                }
            }
            .padding()
        }
        .frame(width: 460, height: 460)
    }

    private func save() {
        let group = RouteGroup(id: editing.group.id, name: trimmedName, networks: parsed.networks, domains: parsed.domains.isEmpty ? nil : parsed.domains)
        groups.upsert(group)
        onSave(group)
        dismiss()
    }
}

struct RouteGroupsSettingsTab: View {
    @Environment(RouteGroupStore.self) private var groups
    @State private var editing: RouteGroupEditing?
    @State private var pendingDeletion: RouteGroup?

    var body: some View {
        Form {
            Section {
                ForEach(groups.allGroups) { group in
                    row(for: group)
                }
            } header: {
                Text("Network groups")
            } footer: {
                Text("A group can be enabled in any profile. Routes from the server to these networks are not added to the tunnel, so traffic to them goes the usual way.")
            }
            Section {
                Button("New Group…") { editing = .create() }
            }
            if let error = groups.lastError {
                Label(error, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { item in
            RouteGroupEditor(editing: item)
        }
        .confirmationDialog(
            "Delete group “\(pendingDeletion?.name ?? "")”?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let group = pendingDeletion { groups.remove(group.id) }
                pendingDeletion = nil
            }
        } message: {
            Text("Profiles that have it enabled will stop using it.")
        }
    }

    private func row(for group: RouteGroup) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.name)
                Text(group.isBuiltIn ? String(localized: "\(group.summary) · built-in") : group.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if group.isBuiltIn {
                Button("View") { editing = RouteGroupEditing(group: group, mode: .view) }
                Button("Duplicate") { editing = .create(networks: group.networks, domains: group.domains ?? [], name: String(localized: "\(group.name) — copy")) }
            } else {
                Button("Edit") { editing = RouteGroupEditing(group: group, mode: .edit) }
                Button {
                    pendingDeletion = group
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete")
            }
        }
    }
}
