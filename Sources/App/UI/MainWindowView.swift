import AppKit
import SwiftUI

enum MainSheet: Identifiable {
    case certificate(CertTrustPrompt)
    case form(AuthFormPrompt)
    case helper
    case banner(String)
    case editor(EditorTarget)

    var id: String {
        switch self {
        case .certificate(let prompt): "cert-\(prompt.id)"
        case .form(let prompt): "form-\(prompt.id)"
        case .helper: "helper"
        case .banner: "banner"
        case .editor(let target): "editor-\(target.id)"
        }
    }
}

struct MainWindowView: View {
    @Environment(VPNController.self) private var controller
    @Environment(ProfileStore.self) private var profiles
    @Environment(\.openWindow) private var openWindow
    @AppStorage(AppSettingsKey.selectedProfileID) private var selectedIDString = ""
    @State private var pendingDeletion: VPNProfile?

    private var router: UIRouter { .shared }

    private var selectedID: UUID? { UUID(uuidString: selectedIDString) }

    private var selectedProfile: VPNProfile? { profiles.profile(id: selectedID) }

    private var selection: Binding<UUID?> {
        Binding(
            get: { selectedID },
            set: { selectedIDString = $0?.uuidString ?? "" }
        )
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
        } detail: {
            detail
                .safeAreaInset(edge: .top, spacing: 0) { errorBanners }
                .toolbar { detailToolbar }
        }
        .sheet(item: activeSheet) { sheet in
            sheetContent(sheet)
        }
        .confirmationDialog(
            "Delete profile “\(pendingDeletion?.name ?? "")”?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { profile in
            Button("Delete", role: .destructive) {
                profiles.remove(profile.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The saved password and profile secrets will be removed from the Keychain.")
        }
        .onAppear {
            ensureSelection()
            updateStatsPolling()
        }
        .onDisappear {
            controller.setStatsPolling(false)
        }
        .onChange(of: controller.phase) {
            updateStatsPolling()
        }
        .onChange(of: profiles.profiles.map(\.id)) {
            ensureSelection()
        }
        .onChange(of: controller.activeProfileID) { _, newValue in
            if let newValue { selectedIDString = newValue.uuidString }
        }
    }

    private var sidebar: some View {
        List(selection: selection) {
            ForEach(profiles.profiles) { profile in
                ProfileRow(profile: profile, phase: controller.phase(for: profile.id))
                    .tag(profile.id)
                    .contextMenu { contextMenu(for: profile) }
            }
            .onMove { profiles.move(fromOffsets: $0, toOffset: $1) }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    router.editorTarget = .new
                } label: {
                    Label("New Profile", systemImage: "plus")
                }
                .help("New Profile")
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for profile: VPNProfile) -> some View {
        let phase = controller.phase(for: profile.id)
        Button(phase == .idle ? String(localized: "Connect") : String(localized: "Disconnect")) {
            controller.toggle(profile.id)
        }
        .disabled(phase == .idle && controller.isBusy)
        Divider()
        Button("Edit…") {
            router.editorTarget = .edit(profile.id)
        }
        Button("Duplicate") {
            if let copy = profiles.duplicate(profile.id) {
                selectedIDString = copy.id.uuidString
            }
        }
        Divider()
        Button("Delete…", role: .destructive) {
            pendingDeletion = profile
        }
        .disabled(controller.activeProfileID == profile.id && controller.isBusy)
    }

    @ViewBuilder
    private var detail: some View {
        if profiles.profiles.isEmpty {
            ContentUnavailableView {
                Label("No Profiles", systemImage: "lock.shield")
            } description: {
                Text("Add a VPN server to connect to it from the window or the menu bar.")
            } actions: {
                Button("Add Profile") {
                    router.editorTarget = .new
                }
                .buttonStyle(.borderedProminent)
            }
        } else if let profile = selectedProfile {
            ProfileDetailView(profile: profile)
        } else {
            ContentUnavailableView("No Profile Selected", systemImage: "sidebar.left", description: Text("Select a profile in the sidebar."))
        }
    }

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                if let id = selectedID { router.editorTarget = .edit(id) }
            } label: {
                Label("Edit Profile", systemImage: "pencil")
            }
            .help("Edit Profile")
            .disabled(selectedProfile == nil)

            Button {
                openWindow(id: SceneID.log)
            } label: {
                Label("Log", systemImage: "doc.text.magnifyingglass")
            }
            .help("Open Log")
        }
    }

    @ViewBuilder
    private var errorBanners: some View {
        @Bindable var controller = controller
        @Bindable var profiles = profiles
        if controller.lastError != nil || profiles.lastError != nil {
            VStack(spacing: 8) {
                if let message = controller.lastError {
                    ErrorBanner(message: message) { controller.lastError = nil }
                }
                if let message = profiles.lastError {
                    ErrorBanner(message: message) { profiles.lastError = nil }
                }
            }
            .padding([.horizontal, .top], 12)
        }
    }

    private var currentSheet: MainSheet? {
        if let prompt = controller.certPrompt { return .certificate(prompt) }
        if let prompt = controller.formPrompt { return .form(prompt) }
        if controller.helperPromptVisible { return .helper }
        if let banner = controller.bannerText { return .banner(banner) }
        if let target = router.editorTarget { return .editor(target) }
        return nil
    }

    private var activeSheet: Binding<MainSheet?> {
        Binding(
            get: { currentSheet },
            set: { newValue in
                guard newValue == nil, let current = currentSheet else { return }
                dismiss(current)
            }
        )
    }

    private func dismiss(_ sheet: MainSheet) {
        switch sheet {
        case .certificate(let prompt):
            if controller.certPrompt?.id == prompt.id { controller.resolveCertTrust(.reject) }
        case .form(let prompt):
            if controller.formPrompt?.id == prompt.id { controller.submitForm(nil) }
        case .helper:
            controller.dismissHelperPrompt()
        case .banner:
            controller.bannerText = nil
        case .editor:
            router.editorTarget = nil
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: MainSheet) -> some View {
        switch sheet {
        case .certificate(let prompt):
            CertTrustSheet(prompt: prompt) { controller.resolveCertTrust($0) }
        case .form(let prompt):
            AuthFormSheet(prompt: prompt) { controller.submitForm($0) }
        case .helper:
            HelperInstallSheet()
        case .banner(let text):
            ServerBannerSheet(text: text)
        case .editor(let target):
            switch target {
            case .new:
                ProfileEditorView(profile: nil) { router.editorTarget = nil }
            case .edit(let id):
                if let profile = profiles.profile(id: id) {
                    ProfileEditorView(profile: profile) { router.editorTarget = nil }
                } else {
                    VStack(spacing: 16) {
                        ContentUnavailableView("Profile Not Found", systemImage: "questionmark.folder")
                        Button("Close") { router.editorTarget = nil }
                            .keyboardShortcut(.cancelAction)
                    }
                    .padding()
                    .frame(width: 360, height: 220)
                }
            }
        }
    }

    private func ensureSelection() {
        if selectedProfile == nil {
            selectedIDString = profiles.profiles.first?.id.uuidString ?? ""
        }
    }

    private func updateStatsPolling() {
        controller.setStatsPolling(controller.phase == .connected)
    }
}

private struct ProfileRow: View {
    let profile: VPNProfile
    let phase: ConnectionPhase

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(phase.tint)
                .frame(width: 8, height: 8)
                .help(phase.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .lineLimit(1)
                Text("\(profile.host) · \(VPNProtocolOption.title(for: profile.protocolName))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
    }
}
