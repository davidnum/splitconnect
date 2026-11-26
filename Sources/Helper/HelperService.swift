import Foundation

final class HelperService: NSObject, NSXPCListenerDelegate {
    private let tunnel: TunnelController

    init(tunnel: TunnelController) {
        self.tunnel = tunnel
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let requirement = Self.clientRequirement() else {
            NSLog("SplitConnectHelper: client requirement is missing or not owned by root, rejecting connection")
            return false
        }
        connection.setCodeSigningRequirement(requirement)
        let client = ClientConnection(connection: connection, tunnel: tunnel)
        connection.exportedInterface = NSXPCInterface(with: HelperProtocol.self)
        connection.exportedObject = client
        connection.remoteObjectInterface = NSXPCInterface(with: HelperClientProtocol.self)
        connection.invalidationHandler = { [weak client] in client?.detach() }
        connection.resume()
        return true
    }

    private static func clientRequirement() -> String? {
        let path = HelperConstants.clientRequirementPath
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              (attributes[.ownerAccountID] as? NSNumber)?.intValue == 0,
              let text = try? String(contentsOfFile: path, encoding: .utf8)
        else { return nil }
        let requirement = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return requirement.isEmpty ? nil : requirement
    }
}

final class ClientConnection: NSObject, HelperProtocol {
    private weak var connection: NSXPCConnection?
    private let tunnel: TunnelController
    private let id = UUID()
    private let lock = NSLock()
    private var attached = false

    init(connection: NSXPCConnection, tunnel: TunnelController) {
        self.connection = connection
        self.tunnel = tunnel
    }

    func detach() {
        tunnel.removeObserver(id)
    }

    func ping(reply: @escaping (Int) -> Void) {
        attachIfNeeded()
        reply(HelperConstants.protocolVersion)
    }

    func startTunnel(_ request: Data, reply: @escaping (String?) -> Void) {
        attachIfNeeded()
        do {
            let decoded = try JSONDecoder().decode(TunnelRequest.self, from: request)
            try decoded.validate()
            reply(tunnel.start(decoded))
        } catch {
            reply(error.localizedDescription)
        }
    }

    func updateBypassHosts(_ request: Data, reply: @escaping (String?) -> Void) {
        attachIfNeeded()
        do {
            let decoded = try JSONDecoder().decode(BypassHostsRequest.self, from: request)
            try decoded.validate()
            reply(tunnel.updateBypassHosts(decoded))
        } catch {
            reply(error.localizedDescription)
        }
    }

    func stopTunnel(reply: @escaping () -> Void) {
        attachIfNeeded()
        tunnel.stop()
        reply()
    }

    func reconnectTunnel() {
        attachIfNeeded()
        tunnel.reconnect()
    }

    func currentStatus(reply: @escaping (Data) -> Void) {
        attachIfNeeded()
        reply((try? JSONEncoder().encode(tunnel.currentStatus())) ?? Data())
    }

    func requestStats() {
        attachIfNeeded()
        tunnel.requestStats()
    }

    private func attachIfNeeded() {
        lock.lock()
        let shouldAttach = !attached
        attached = true
        lock.unlock()
        guard shouldAttach else { return }
        tunnel.addObserver(id) { [weak self] event in
            self?.send(event)
        }
    }

    private func send(_ event: HelperEvent) {
        guard let data = event.encoded(),
              let proxy = connection?.remoteObjectProxyWithErrorHandler({ _ in }) as? HelperClientProtocol
        else { return }
        proxy.helperEvent(data)
    }
}
