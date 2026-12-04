#if os(macOS)
import Foundation
import Darwin
import ChargeGuardIPC
import ChargeGuardHelperCore

@objc public protocol ChargeGuardXPCProtocol {
    func exchange(_ request: Data, withReply reply: @escaping (Data) -> Void)
}

// Deliberately test-only: anonymous endpoint, same-process check, no service
// registration, no elevated privileges, no identity or authorization claims.
public final class AnonymousXPCServer: NSObject, NSXPCListenerDelegate {
    private let listener = NSXPCListener.anonymous()
    private let lock = NSLock()
    private let gate: RequestSecurityGate
    private let host: PeerIdentity
    private var connections: [ObjectIdentifier: NSXPCConnection] = [:]
    private var closed = false
    private let dropReplies: Bool

    public init(mode: HelperMode = .statusOnly, dropReplies: Bool = false) {
        let identity = PeerIdentity(pid: ProcessInfo.processInfo.processIdentifier, effectiveUID: geteuid())
        host = identity
        gate = RequestSecurityGate(service: HelperService(mode: mode, anonymousXPC: true), host: identity)
        self.dropReplies = dropReplies
        super.init()
        listener.delegate = self
        listener.resume()
    }
    public var endpoint: NSXPCListenerEndpoint { listener.endpoint }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let peer = PeerIdentity(pid: connection.processIdentifier, effectiveUID: connection.effectiveUserIdentifier)
        guard !closed, peer == host,
              connections.count < 8 else { return false }
        let key = ObjectIdentifier(connection)
        connection.exportedInterface = NSXPCInterface(with: ChargeGuardXPCProtocol.self)
        connection.exportedObject = Endpoint(gate: gate, peer: peer, dropReplies: dropReplies)
        connection.invalidationHandler = { [weak self] in self?.remove(key) }
        connections[key] = connection
        connection.resume()
        return true
    }
    private func remove(_ key: ObjectIdentifier) {
        lock.lock()
        connections.removeValue(forKey: key)
        lock.unlock()
    }
    public func stop() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        let active = Array(connections.values)
        connections.removeAll()
        lock.unlock()
        listener.invalidate()
        active.forEach { $0.invalidate() }
    }
    deinit { stop() }

    private final class Endpoint: NSObject, ChargeGuardXPCProtocol {
        private let lock = NSLock()
        private var used = false
        let gate: RequestSecurityGate
        let peer: PeerIdentity
        let dropReplies: Bool
        init(gate: RequestSecurityGate, peer: PeerIdentity, dropReplies: Bool) {
            self.gate = gate; self.peer = peer; self.dropReplies = dropReplies
        }
        func exchange(_ request: Data, withReply reply: @escaping (Data) -> Void) {
            lock.lock()
            let first = !used
            used = true
            lock.unlock()
            guard first else { reply(Data()); return }
            guard !dropReplies else { return }
            reply(gate.reply(to: request, peer: peer))
        }
    }
}

// One request per connection. Completion fires at most once across reply,
// timeout, interruption and invalidation races. No automatic retry.
public enum AnonymousXPCClient {
    public static func send(_ request: IPCRequest, to endpoint: NSXPCListenerEndpoint,
                            timeout: TimeInterval = 5,
                            completion: @escaping (Result<Data, Error>) -> Void) {
        guard timeout.isFinite, (0.05...30).contains(timeout) else {
            completion(.failure(IPCTransportError.invalidTimeout)); return
        }
        let data: Data
        do { data = try IPCRequestCodec.encode(request) }
        catch { completion(.failure(error)); return }
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        let pending = Pending(connection: connection, completion: completion)
        connection.remoteObjectInterface = NSXPCInterface(with: ChargeGuardXPCProtocol.self)
        connection.interruptionHandler = { [weak pending] in pending?.finish(.failure(IPCTransportError.disconnected)) }
        connection.invalidationHandler = { [weak pending] in pending?.finish(.failure(IPCTransportError.disconnected)) }
        connection.resume()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            pending.finish(.failure(IPCTransportError.timeout))
        }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak pending] _ in
            pending?.finish(.failure(IPCTransportError.disconnected))
        }) as? ChargeGuardXPCProtocol else {
            pending.finish(.failure(IPCTransportError.disconnected)); return
        }
        proxy.exchange(data) { [weak pending] reply in
            do {
                try IPCReplyValidator.validate(reply, for: request)
                pending?.finish(.success(reply))
            } catch { pending?.finish(.failure(error)) }
        }
    }

    private final class Pending {
        private let lock = NSLock()
        private var connection: NSXPCConnection?
        private var completion: ((Result<Data, Error>) -> Void)?
        init(connection: NSXPCConnection, completion: @escaping (Result<Data, Error>) -> Void) {
            self.connection = connection; self.completion = completion
        }
        func finish(_ result: Result<Data, Error>) {
            lock.lock()
            guard let callback = completion else { lock.unlock(); return }
            let active = connection
            completion = nil; connection = nil
            lock.unlock()
            active?.invalidate()
            callback(result)
        }
    }
}
#endif
