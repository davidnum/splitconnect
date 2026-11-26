import Foundation

final class TunnelController: @unchecked Sendable {
    typealias Observer = (HelperEvent) -> Void

    private let queue = DispatchQueue(label: "io.github.davidnum.splitconnect.helper.tunnel")
    private var status = TunnelStatus()
    private var session: TunnelSession?
    private var bypassRouter: BypassHostRouter?
    private var observers: [UUID: Observer] = [:]

    var isActive: Bool {
        queue.sync { session != nil }
    }

    func addObserver(_ id: UUID, _ observer: @escaping Observer) {
        queue.sync { observers[id] = observer }
    }

    func removeObserver(_ id: UUID) {
        queue.sync { observers[id] = nil }
    }

    func currentStatus() -> TunnelStatus {
        queue.sync { status }
    }

    func start(_ request: TunnelRequest) -> String? {
        queue.sync {
            guard session == nil else { return "Tunnel is already running; disconnect first" }
            dropBypassRouter()
            let newSession = TunnelSession(request: request, controller: self)
            session = newSession
            status = TunnelStatus(
                phase: .connecting,
                sessionID: request.sessionID,
                profileID: request.profileID,
                profileName: request.profileName
            )
            broadcast(.status(status))
            newSession.start()
            return nil
        }
    }

    func stop() {
        queue.sync {
            guard let session else { return }
            status.phase = .disconnecting
            status.endedByUser = true
            broadcast(.status(status))
            session.cancel()
        }
    }

    func requestStats() {
        queue.sync { session }?.requestStats()
    }

    func reconnect() {
        queue.sync { session }?.reconnect()
    }

    func updateBypassHosts(_ request: BypassHostsRequest) -> String? {
        queue.sync {
            guard let session, session.request.sessionID == request.sessionID else { return "No active session" }
            guard status.phase == .connected, var info = status.info else { return "Tunnel is not connected yet" }
            guard let interface = info.interfaceName, let gateway = info.gateway else { return "Tunnel details are not available yet" }
            let router: BypassHostRouter
            if let existing = bypassRouter {
                existing.updateTunnel(interface: interface, vpnGateway: gateway)
                router = existing
            } else {
                router = makeBypassRouter(interface: interface, gateway: gateway)
                bypassRouter = router
            }
            info.bypassHosts = router.apply(request.addresses)
            status.info = info
            broadcast(.status(status))
            return nil
        }
    }

    func sessionLog(level: Int, message: String) {
        queue.async { [self] in
            broadcast(.log(level: level, message: message))
        }
    }

    func sessionStats(_ stats: TunnelStats) {
        queue.async { [self] in
            status.stats = stats
            broadcast(.stats(stats))
        }
    }

    func sessionConnected(_ source: TunnelSession, info: TunnelInfo) {
        queue.async { [self] in
            guard session === source else { return }
            status.phase = .connected
            status.connectedAt = Date()
            status.info = info
            broadcast(.status(status))
        }
    }

    func sessionReconnected(_ source: TunnelSession, info: TunnelInfo) {
        queue.async { [self] in
            guard session === source else { return }
            var info = info
            if let router = bypassRouter, let interface = info.interfaceName, let gateway = info.gateway {
                router.updateTunnel(interface: interface, vpnGateway: gateway)
                info.bypassHosts = router.reapply()
            }
            status.info = info
            broadcast(.log(level: 1, message: "Connection restored"))
            broadcast(.status(status))
        }
    }

    func sessionEnded(_ source: TunnelSession, error: String?, byUser: Bool) {
        queue.async { [self] in
            guard session === source else { return }
            session = nil
            dropBypassRouter()
            status = TunnelStatus(
                phase: .idle,
                sessionID: source.request.sessionID,
                profileID: source.request.profileID,
                profileName: source.request.profileName,
                lastError: byUser ? nil : error,
                endedByUser: byUser
            )
            broadcast(.status(status))
        }
    }

    private func makeBypassRouter(interface: String, gateway: String) -> BypassHostRouter {
        BypassHostRouter(tunnelInterface: interface, vpnGateway: gateway) { [weak self] message in
            self?.broadcast(.log(level: 1, message: message))
        }
    }

    private func dropBypassRouter() {
        bypassRouter?.removeAll()
        bypassRouter = nil
    }

    private func broadcast(_ event: HelperEvent) {
        observers.values.forEach { $0(event) }
    }
}
