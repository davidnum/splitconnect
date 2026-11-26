import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum RouteFilter: String, CaseIterable, Identifiable {
    case all
    case tunnel
    case bypass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .tunnel: String(localized: "Tunnel")
        case .bypass: String(localized: "Bypass")
        }
    }

    func includes(_ row: RouteTableRow) -> Bool {
        switch self {
        case .all: true
        case .tunnel: !row.isBypass
        case .bypass: row.isBypass
        }
    }
}

struct RoutesView: View {
    @Environment(VPNController.self) private var controller
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var filter = RouteFilter.all
    @State private var addressText = ""
    @State private var isChecking = false
    @State private var checkResults: [AddressCheckResult] = []
    @State private var checkError: String?
    @State private var errorMessage: String?

    private var info: TunnelInfo { controller.tunnelStatus.info ?? TunnelInfo() }

    private var rows: [RouteTableRow] {
        let profile = controller.profiles.profile(id: controller.activeProfileID)
        let enabled = Set(profile?.excludedRouteGroups ?? [])
        return RoutesLogic.rows(
            info: info,
            domainsByAddress: controller.bypassDomainsByAddress,
            groups: controller.routeGroups.allGroups.filter { enabled.contains($0.id) },
            extraNetworks: profile?.excludedRoutes ?? []
        )
    }

    var body: some View {
        let allRows = rows
        let visible = allRows.filter { filter.includes($0) && RoutesLogic.matches($0, query: searchText) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Search", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                Picker("Route", selection: $filter) {
                    ForEach(RouteFilter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Text("\(visible.count) of \(allRows.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button {
                    Formatting.copyToPasteboard(RoutesLogic.tsv(visible))
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                Button {
                    export(visible)
                } label: {
                    Label("Export…", systemImage: "square.and.arrow.up")
                }
            }

            Table(visible) {
                TableColumn("Network") { row in
                    Text(row.network).monospaced()
                }
                .width(min: 120, ideal: 150, max: 220)
                TableColumn("Route") { row in
                    Text(row.routeTitle)
                        .foregroundStyle(row.isBypass ? Color.orange : Color.primary)
                }
                .width(min: 60, ideal: 70, max: 100)
                TableColumn("Reason") { row in
                    Text(row.reason).help(row.reason)
                }
            }
            .overlay {
                if visible.isEmpty {
                    ContentUnavailableView(
                        allRows.isEmpty ? String(localized: "No routes") : String(localized: "No results"),
                        systemImage: allRows.isEmpty ? "arrow.triangle.branch" : "magnifyingglass"
                    )
                }
            }
            .frame(minHeight: 200)

            refreshSection
            Divider()
            checkSection(allRows)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 720, height: 520)
        .alert("Couldn’t Save Routes", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var refreshSection: some View {
        HStack(alignment: .firstTextBaseline) {
            Button("Refresh Domains") {
                controller.refreshBypassHosts()
            }
            if let date = controller.bypassRefreshedAt {
                HStack(spacing: 4) {
                    Text("Updated")
                    Text(date, format: .relative(presentation: .named))
                }
                .foregroundStyle(.secondary)
            }
            if !controller.unresolvedBypassDomains.isEmpty {
                Text("Unresolved: \(controller.unresolvedBypassDomains.joined(separator: ", "))")
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .help(controller.unresolvedBypassDomains.joined(separator: ", "))
            }
            Spacer()
        }
    }

    private func checkSection(_ allRows: [RouteTableRow]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Check address").font(.headline)
            HStack {
                TextField("IP address or domain", text: $addressText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { check(allRows) }
                Button("Check") { check(allRows) }
                    .disabled(isChecking || addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if isChecking {
                    ProgressView().controlSize(.small)
                }
            }
            if let checkError {
                Text(checkError).foregroundStyle(.red)
            }
            ForEach(checkResults) { result in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(result.address): \(result.verdict)").monospaced()
                    Text(result.reason).foregroundStyle(.secondary)
                }
                .textSelection(.enabled)
            }
        }
    }

    private func check(_ allRows: [RouteTableRow]) {
        let input = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        checkResults = []
        checkError = nil
        let isAddress = IPv4Network.parseAddress(input) != nil
        guard isAddress || RoutesLogic.isValidHostname(input) else {
            checkError = String(localized: "Enter an IPv4 address or a domain name")
            return
        }
        let tunnelInterface = info.interfaceName
        isChecking = true
        Task {
            let outcome = await Task.detached { () -> [(String, RouteGetResult?)] in
                let addresses = isAddress ? [input] : HostResolver.ipv4Addresses(for: input)
                return addresses.map { ($0, RoutesLogic.runRouteGet(address: $0)) }
            }.value
            isChecking = false
            if outcome.isEmpty {
                checkError = String(localized: "Could not resolve \(input)")
                return
            }
            checkResults = outcome.map { address, result in
                let verdict = result.map { RoutesLogic.verdict(for: $0, tunnelInterface: tunnelInterface) }
                    ?? String(localized: "Route not found")
                let match = IPv4Network.parseAddress(address).flatMap { RoutesLogic.longestMatch(address: $0, in: allRows) }
                return AddressCheckResult(
                    address: address,
                    verdict: verdict,
                    reason: match?.reason ?? String(localized: "Default route")
                )
            }
        }
    }

    private func export(_ rows: [RouteTableRow]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SplitConnect-routes.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        let text = RoutesLogic.tsv(rows)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
