import Foundation

enum HelperClientError: LocalizedError {
    case unavailable(String)
    case timeout
    case badResponse

    var errorDescription: String? {
        switch self {
        case .unavailable(let reason): String(localized: "Helper unavailable: \(reason)")
        case .timeout: String(localized: "The helper did not respond in time")
        case .badResponse: String(localized: "The helper returned an unrecognized response")
        }
    }
}

@MainActor
final class HelperClient: NSObject, HelperClientProtocol {
    var onEvent: ((HelperEvent) -> Void)?
    var onConnectionLost: (() -> Void)?

    private var connection: NSXPCConnection?

    nonisolated func helperEvent(_ event: Data) {
        guard let decoded = HelperEvent.decode(event) else { return }
        Task { @MainActor in
            self.onEvent?(decoded)
        }
    }

    func reset() {
        connection?.invalidate()
        connection = nil
    }

    func ping() async throws -> Int {
        try await call(timeout: 4) { proxy, reply in proxy.ping(reply: reply) }
    }

    func start(_ request: TunnelRequest) async throws -> String? {
        let data = try JSONEncoder().encode(request)
        return try await call(timeout: 15) { proxy, reply in proxy.startTunnel(data, reply: reply) }
    }

    func stop() async throws {
        try await call(timeout: 15) { proxy, reply in proxy.stopTunnel { reply(()) } }
    }

    func status() async throws -> TunnelStatus {
        let data: Data = try await call(timeout: 5) { proxy, reply in proxy.currentStatus(reply: reply) }
        guard let status = try? JSONDecoder().decode(TunnelStatus.self, from: data) else { throw HelperClientError.badResponse }
        return status
    }

    func updateBypassHosts(_ request: BypassHostsRequest) async throws -> String? {
        let data = try JSONEncoder().encode(request)
        return try await call(timeout: 30) { proxy, reply in proxy.updateBypassHosts(data, reply: reply) }
    }

    func requestStats() {
        (activeConnection().remoteObjectProxyWithErrorHandler { _ in } as? HelperProtocol)?.requestStats()
    }

    func reconnect() {
        (activeConnection().remoteObjectProxyWithErrorHandler { _ in } as? HelperProtocol)?.reconnectTunnel()
    }

    private func activeConnection() -> NSXPCConnection {
        if let connection { return connection }
        let connection = NSXPCConnection(machServiceName: HelperConstants.machServiceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
        connection.exportedInterface = NSXPCInterface(with: HelperClientProtocol.self)
        connection.exportedObject = self
        connection.invalidationHandler = { [weak self] in
            Task { @MainActor in
                self?.connection = nil
                self?.onConnectionLost?()
            }
        }
        connection.interruptionHandler = { [weak self] in
            Task { @MainActor in
                self?.onConnectionLost?()
            }
        }
        connection.resume()
        self.connection = connection
        return connection
    }

    private func call<T>(timeout: TimeInterval, _ body: @escaping (HelperProtocol, @escaping (T) -> Void) -> Void) async throws -> T {
        let connection = activeConnection()
        return try await withCheckedThrowingContinuation { continuation in
            let once = OnceGate()
            let finish: (Result<T, Error>) -> Void = { result in
                if once.claim() { continuation.resume(with: result) }
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                finish(.failure(HelperClientError.unavailable(error.localizedDescription)))
            }
            guard let helper = proxy as? HelperProtocol else {
                finish(.failure(HelperClientError.badResponse))
                return
            }
            body(helper) { value in finish(.success(value)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                finish(.failure(HelperClientError.timeout))
            }
        }
    }
}

final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
