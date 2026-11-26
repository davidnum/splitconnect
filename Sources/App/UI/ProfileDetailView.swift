import SwiftUI

struct ProfileDetailView: View {
    let profile: VPNProfile

    @Environment(VPNController.self) private var controller

    private var phase: ConnectionPhase { controller.phase(for: profile.id) }

    private var isActive: Bool { controller.activeProfileID == profile.id }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                header
                actionButton
                if isActive && phase == .connected {
                    GroupBox {
                        ConnectionInfoGrid(status: controller.tunnelStatus, stats: controller.stats)
                            .padding(8)
                    } label: {
                        Label("Connection", systemImage: "network")
                    }
                } else if phase == .idle {
                    GroupBox {
                        ProfileSummaryGrid(profile: profile)
                            .padding(8)
                    } label: {
                        Label("Profile", systemImage: "person.text.rectangle")
                    }
                }
            }
            .padding(32)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(profile.name)
        .navigationSubtitle(phase.title)
    }

    private var header: some View {
        VStack(spacing: 8) {
            Image(systemName: phase.symbolName)
                .font(.system(size: 64, weight: .regular))
                .foregroundStyle(phase.tint)
                .symbolEffect(.pulse, isActive: phase.isTransitioning)
                .contentTransition(.symbolEffect(.replace))
                .padding(.bottom, 4)
            Text(profile.name)
                .font(.title.bold())
                .multilineTextAlignment(.center)
            Text("\(profile.host) · \(VPNProtocolOption.title(for: profile.protocolName))")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text(phase.title)
                .font(.callout.weight(.medium))
                .foregroundStyle(phase == .idle ? Color.secondary : phase.tint)
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch phase {
        case .idle:
            Button {
                controller.connect(profile.id)
            } label: {
                Text("Connect").frame(minWidth: 140)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(controller.isBusy && !isActive)
            .help(controller.isBusy && !isActive ? String(localized: "Disconnect the active connection first") : String(localized: "Connect (⌘K)"))
        case .authenticating, .connecting:
            Button {
                controller.disconnect()
            } label: {
                Text("Cancel").frame(minWidth: 140)
            }
            .controlSize(.large)
            .help("Cancel connection (⌘K)")
        case .connected:
            Button {
                controller.disconnect()
            } label: {
                Text("Disconnect").frame(minWidth: 140)
            }
            .controlSize(.large)
            .help("Disconnect (⌘K)")
        case .disconnecting:
            Button {} label: {
                Text("Disconnecting…").frame(minWidth: 140)
            }
            .controlSize(.large)
            .disabled(true)
        }
    }
}

private struct InfoRow<Value: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder let value: Value

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            value
                .gridColumnAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ConnectionInfoGrid: View {
    let status: TunnelStatus
    let stats: TunnelStats?

    @State private var showRoutes = false

    private var info: TunnelInfo { status.info ?? TunnelInfo() }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            InfoRow(label: "Connection time") {
                if let connectedAt = status.connectedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(Formatting.uptime(from: connectedAt, to: context.date))
                            .monospacedDigit()
                    }
                } else {
                    Text("—")
                }
            }
            InfoRow(label: "IPv4") {
                if let address = info.ipv4Address {
                    HStack(spacing: 6) {
                        Text([address, info.ipv4Netmask].compactMap { $0 }.joined(separator: "/"))
                            .monospaced()
                        CopyButton(text: address)
                    }
                } else {
                    Text("—")
                }
            }
            InfoRow(label: "IPv6") {
                if let address = info.ipv6Address {
                    HStack(spacing: 6) {
                        Text(address).monospaced()
                        CopyButton(text: address)
                    }
                } else {
                    Text("—")
                }
            }
            InfoRow(label: "DNS servers") {
                Text(info.dnsServers.isEmpty ? "—" : info.dnsServers.joined(separator: ", "))
                    .monospaced()
            }
            InfoRow(label: "Split-DNS domains") {
                Text(splitDomains)
            }
            InfoRow(label: "Interface") {
                Text(info.interfaceName ?? "—").monospaced()
            }
            InfoRow(label: "TLS cipher") {
                Text(info.cstpCipher ?? "—")
            }
            InfoRow(label: "DTLS cipher") {
                Text(info.dtlsCipher.nilIfBlank ?? String(localized: "not used"))
            }
            InfoRow(label: "Routes") {
                HStack(spacing: 8) {
                    Text(info.routes.isEmpty ? String(localized: "All traffic") : RoutesLogic.summary(for: info))
                    Button("Show…") { showRoutes = true }
                        .controlSize(.small)
                }
            }
            InfoRow(label: "Received / Sent") {
                if let stats {
                    Text("\(Formatting.bytes(stats.rxBytes)) / \(Formatting.bytes(stats.txBytes))")
                        .monospacedDigit()
                } else {
                    Text("—")
                }
            }
        }
        .textSelection(.enabled)
        .sheet(isPresented: $showRoutes) {
            RoutesView()
        }
    }

    private var splitDomains: String {
        var domains = info.splitDNSDomains
        if domains.isEmpty, let domain = info.domain.nilIfBlank {
            domains = [domain]
        }
        return domains.isEmpty ? "—" : domains.joined(separator: ", ")
    }
}

private struct ProfileSummaryGrid: View {
    let profile: VPNProfile

    @Environment(RouteGroupStore.self) private var routeGroups

    private var excludedSummary: String {
        let selected = Set(profile.excludedRouteGroups ?? [])
        var parts = routeGroups.allGroups.filter { selected.contains($0.id) }.map(\.name)
        let extra = profile.excludedRoutes?.count ?? 0
        if extra > 0 {
            parts.append(ExcludedRoutes.countLabel(extra))
        }
        return parts.isEmpty ? "—" : parts.joined(separator: ", ")
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            InfoRow(label: "Username") {
                Text(profile.username.nilIfBlank ?? "—")
            }
            InfoRow(label: "Group") {
                Text(profile.groupName.nilIfBlank ?? "—")
            }
            InfoRow(label: "Protocol") {
                Text(VPNProtocolOption.title(for: profile.protocolName))
            }
            InfoRow(label: "Password in Keychain") {
                Text(profile.savePassword ? String(localized: "yes") : String(localized: "no"))
            }
            InfoRow(label: "Server certificate") {
                if let hash = profile.serverCertHash.nilIfBlank {
                    Text(hash)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(hash)
                } else {
                    Text("system validation")
                }
            }
            InfoRow(label: "One-time password") {
                Text(profile.tokenMode.title)
            }
            InfoRow(label: "Sign-in") {
                Text(profile.batchMode ? String(localized: "automatic") : String(localized: "via form"))
            }
            InfoRow(label: "Bypass") {
                Text(excludedSummary)
            }
        }
        .textSelection(.enabled)
    }
}
